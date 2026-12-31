defmodule NxQuantum.CompiledEvolutionTest do
  use ExUnit.Case, async: false

  alias Nx.Defn.Evaluator
  alias NxQuantum.Adapters.Simulators.StateVector
  alias NxQuantum.Adapters.Simulators.StateVector.Cache
  alias NxQuantum.Adapters.Simulators.StateVector.CompiledEvolution
  alias NxQuantum.Adapters.Simulators.StateVector.Float64Path
  alias NxQuantum.Circuit
  alias NxQuantum.GateOperation

  defp add(circuit, name, wires, params \\ []), do: Circuit.add_gate(circuit, GateOperation.new(name, wires, params))

  test "whole-plan evolution preserves wire order and phases" do
    circuit =
      [qubits: 3]
      |> Circuit.new()
      |> add(:h, [2])
      |> add(:y, [0])
      |> add(:cnot, [2, 0])
      |> add(:ry, [1], theta: 0.37)
      |> add(:cnot, [0, 2])
      |> add(:rz, [2], theta: -0.71)
      |> add(:rx, [0], theta: 0.24)

    actual = CompiledEvolution.evolve(circuit, compiler: Evaluator)
    expected = Float64Path.evolve(circuit)
    assert Nx.type(actual) == {:c, 64}
    assert Nx.to_number(Nx.reduce_max(Nx.abs(Nx.subtract(actual, expected)))) < 1.0e-6
  end

  test "changing parameters never returns a stale state" do
    for theta <- [0.1, 1.2, -0.5] do
      circuit = [qubits: 1] |> Circuit.new() |> add(:ry, [0], theta: theta)
      state = CompiledEvolution.evolve(circuit, compiler: Evaluator)
      probability = state |> Nx.abs() |> Nx.pow(2) |> Nx.to_flat_list() |> hd()
      assert_in_delta probability, :math.pow(:math.cos(theta / 2), 2), 1.0e-6
    end
  end

  test "fixed-seed circuits up to ten qubits match independent f64 evolution" do
    for seed <- [11, 29, 71], qubits <- 1..10 do
      random = :rand.seed_s(:exsss, {seed, qubits, 7})

      {ops, _random} =
        Enum.map_reduce(1..12, random, fn index, rng ->
          {wire1, rng} = :rand.uniform_s(qubits, rng)
          {value, rng} = :rand.uniform_s(rng)
          wire = wire1 - 1

          op =
            case rem(index, 5) do
              0 -> GateOperation.new(:h, [wire])
              1 -> GateOperation.new(:rx, [wire], theta: value * 2 - 1)
              2 -> GateOperation.new(:ry, [wire], theta: value * 2 - 1)
              3 -> GateOperation.new(:rz, [wire], theta: value * 2 - 1)
              _ when qubits > 1 -> GateOperation.new(:cnot, [wire, rem(wire + 1, qubits)])
              _ -> GateOperation.new(:y, [wire])
            end

          {op, rng}
        end)

      circuit = Enum.reduce(ops, Circuit.new(qubits: qubits), &Circuit.add_gate(&2, &1))
      actual = CompiledEvolution.evolve(circuit, compiler: Evaluator)
      expected = Float64Path.evolve(circuit)
      error = Nx.to_number(Nx.reduce_max(Nx.abs(Nx.subtract(actual, expected))))
      assert error < 1.0e-6, "seed=#{seed}, qubits=#{qubits}, error=#{error}"
    end
  end

  test "empty circuits preserve the zero basis state" do
    actual = CompiledEvolution.evolve(Circuit.new(qubits: 3), compiler: Evaluator)
    assert Nx.to_flat_list(actual) == [Complex.new(1, 0) | List.duplicate(Complex.new(0, 0), 7)]
  end

  test "portable runtime keeps its real evolution path" do
    Cache.reset()
    circuit = [qubits: 1] |> Circuit.new() |> add(:ry, [0], theta: 0.7)
    circuit = %{circuit | measurement: %{observable: :pauli_z, wire: 0}}

    {value, facts} =
      StateVector.expectation_with_simulation(circuit, runtime_profile: :cpu_portable, cache_evolved_state: false)

    assert facts.evolution_path == :real_pauli_z
    assert facts.state_backend == :portable
    assert_in_delta Nx.to_number(value), :math.cos(0.7), 1.0e-6
  end

  if Code.ensure_loaded?(EXLA) do
    setup_all do
      {:ok, _} = Application.ensure_all_started(:exla)
      :ok
    end

    test "compiled runtime evolves a real-eligible circuit on EXLA rather than reporting a portable real path" do
      circuit = [qubits: 2] |> Circuit.new() |> add(:h, [1]) |> add(:cnot, [1, 0])
      circuit = %{circuit | measurement: %{observable: :pauli_z, wire: 1}}

      {actual, facts} =
        StateVector.expectation_with_simulation(circuit,
          runtime_profile: :cpu_compiled,
          cache_evolved_state: false
        )

      assert facts.evolution_path == :complex
      assert facts.state_backend == :compiled
      assert_in_delta Nx.to_number(actual), 0.0, 1.0e-6
    end

    test "EXLA uses fresh values and correct operation ordering across calls" do
      for {theta, reversed?} <- [{0.1, false}, {1.1, false}, {-0.8, true}, {0.1, false}] do
        base = [qubits: 3] |> Circuit.new() |> add(:h, [2])

        circuit =
          if reversed? do
            base |> add(:cnot, [2, 0]) |> add(:ry, [0], theta: theta)
          else
            base |> add(:ry, [0], theta: theta) |> add(:cnot, [2, 0])
          end

        actual =
          circuit |> CompiledEvolution.evolve(compiler: EXLA, client: :host) |> Nx.backend_transfer(Nx.BinaryBackend)

        expected = Float64Path.evolve(circuit)
        assert Nx.to_number(Nx.reduce_max(Nx.abs(Nx.subtract(actual, expected)))) < 1.0e-6
      end
    end

    test "compiled topology is reused for changed angles and CNOT permutations" do
      id = "compiled-evolution-#{System.unique_integer([:positive])}"
      owner = self()
      :ok = :telemetry.attach(id, [:exla, :compilation], fn _, _, _, pid -> send(pid, :compiled) end, owner)
      on_exit(fn -> :telemetry.detach(id) end)

      for {theta, control, target, first?} <- [{0.35, 6, 0, true}, {0.92, 6, 0, false}, {-0.12, 0, 6, false}] do
        circuit =
          [qubits: 7] |> Circuit.new() |> add(:h, [6]) |> add(:ry, [0], theta: theta) |> add(:cnot, [control, target])

        actual = CompiledEvolution.evolve(circuit, compiler: EXLA, client: :host)
        expected = Float64Path.evolve(circuit)

        assert Nx.to_number(Nx.reduce_max(Nx.abs(Nx.subtract(Nx.backend_transfer(actual, Nx.BinaryBackend), expected)))) <
                 1.0e-6

        if first?, do: assert_receive(:compiled, 1000), else: refute_receive(:compiled, 50)
      end
    end

    test "unavailable CUDA retains portable fallback" do
      if !NxQuantum.Runtime.Detection.default_profile_available?(:nvidia_gpu_compiled) do
        circuit = [qubits: 2] |> Circuit.new() |> add(:h, [0])
        circuit = %{circuit | measurement: %{observable: :pauli_z, wire: 0}}

        {_, facts} =
          StateVector.expectation_with_simulation(circuit,
            runtime_profile: :nvidia_gpu_compiled,
            cache_evolved_state: false
          )

        assert facts.evolution_path == :real_pauli_z
        assert facts.state_backend == :portable
      end
    end

    test "explicit compilation does not populate the upstream EXLA cache" do
      cache = NxQuantum.Adapters.Simulators.StateVector.CompiledProgramCache
      cache.reset()
      before = :ets.info(:"Elixir.EXLA.Defn.LockedCache", :size)
      circuit = [qubits: 9] |> Circuit.new() |> add(:rx, [8], theta: 0.987) |> add(:cnot, [8, 3])
      _ = circuit |> CompiledEvolution.evolve(compiler: EXLA, client: :host) |> Nx.to_binary()
      assert :ets.info(:"Elixir.EXLA.Defn.LockedCache", :size) == before
      assert cache.size() == 1
    end

    test "EXLA agrees with f64 reference across widths and seeds" do
      for seed <- [11, 29, 71], qubits <- [1, 4, 10] do
        {ops, _} =
          Enum.map_reduce(1..8, :rand.seed_s(:exsss, {seed, qubits, 19}), fn i, rng ->
            {wire1, rng} = :rand.uniform_s(qubits, rng)
            {value, rng} = :rand.uniform_s(rng)
            wire = wire1 - 1

            op =
              cond do
                rem(i, 4) == 0 and qubits > 1 -> GateOperation.new(:cnot, [wire, rem(wire + 1, qubits)])
                rem(i, 4) == 1 -> GateOperation.new(:y, [wire])
                rem(i, 4) == 2 -> GateOperation.new(:rz, [wire], theta: value * 2 - 1)
                true -> GateOperation.new(:ry, [wire], theta: value * 2 - 1)
              end

            {op, rng}
          end)

        circuit = Enum.reduce(ops, Circuit.new(qubits: qubits), &Circuit.add_gate(&2, &1))

        actual =
          circuit |> CompiledEvolution.evolve(compiler: EXLA, client: :host) |> Nx.backend_transfer(Nx.BinaryBackend)

        expected = Float64Path.evolve(circuit)
        error = Nx.to_number(Nx.reduce_max(Nx.abs(Nx.subtract(actual, expected))))
        assert error < 1.0e-6, "seed=#{seed}, qubits=#{qubits}, error=#{error}"
      end
    end

    test "compiled input tensors of different dtypes keep complex64 state" do
      Cache.reset()

      for angle <- [Nx.tensor(0.5, type: :f64), Nx.tensor(0.5, type: :f32), Nx.tensor(0.5, type: :f64)] do
        circuit = [qubits: 2] |> Circuit.new() |> add(:ry, [0], theta: angle)
        actual = CompiledEvolution.evolve(circuit, compiler: EXLA, client: :host)
        assert Nx.type(actual) == {:c, 64}
        assert_in_delta actual |> Nx.abs() |> Nx.pow(2) |> Nx.sum() |> Nx.to_number(), 1.0, 1.0e-6
      end
    end

    test "coefficient narrowing happens after trigonometry for high-precision angles" do
      for theta <- [0.123456789123, 1_000_000.123456789], type <- [:f32, :f64] do
        Cache.reset()
        angle = Nx.tensor(theta, type: type)
        circuit = [qubits: 3] |> Circuit.new() |> add(:h, [2]) |> add(:rx, [0], theta: angle) |> add(:cnot, [2, 0])

        compiled =
          circuit |> CompiledEvolution.evolve(compiler: EXLA, client: :host) |> Nx.backend_transfer(Nx.BinaryBackend)

        old = 3 |> StateVector.State.initial_state() |> StateVector.State.apply_operations(circuit.operations)
        reference = Float64Path.evolve(circuit)
        assert Nx.type(compiled) == {:c, 64}
        assert Nx.to_number(Nx.reduce_max(Nx.abs(Nx.subtract(compiled, old)))) < 1.0e-6
        assert Nx.to_number(Nx.reduce_max(Nx.abs(Nx.subtract(compiled, reference)))) < 1.0e-6
      end
    end

    test "EXLA circuit agrees with independently constructed dense unitary" do
      circuit =
        [qubits: 3]
        |> Circuit.new()
        |> add(:h, [2])
        |> add(:x, [0])
        |> add(:y, [1])
        |> add(:z, [2])
        |> add(:rx, [0], theta: 0.27)
        |> add(:ry, [2], theta: -0.51)
        |> add(:rz, [1], theta: 0.43)
        |> add(:cnot, [2, 0])
        |> add(:cnot, [0, 1])

      actual = circuit |> CompiledEvolution.evolve(compiler: EXLA, client: :host) |> Nx.backend_transfer(Nx.BinaryBackend)

      expected =
        3
        |> NxQuantum.TestSupport.DenseReference.unitary(circuit.operations)
        |> Nx.slice([0, 0], [8, 1])
        |> Nx.reshape({8})
        |> Nx.take(Nx.tensor([0, 4, 2, 6, 1, 5, 3, 7]))

      assert Nx.to_number(Nx.reduce_max(Nx.abs(Nx.subtract(actual, expected)))) < 1.0e-6
    end

    test "an unavailable compiled backend does not poison a later compiled cache hit" do
      key = "NXQ_PROFILE_CPU_COMPILED_AVAILABLE"
      original = System.get_env(key)
      on_exit(fn -> if original, do: System.put_env(key, original), else: System.delete_env(key) end)
      NxQuantum.Adapters.Simulators.StateVector.EvolvedStateCache.reset()
      circuit = [qubits: 2] |> Circuit.new() |> add(:ry, [0], theta: 0.31)
      circuit = %{circuit | measurement: %{observable: :pauli_z, wire: 0}}
      System.put_env(key, "0")
      {_, fallback} = StateVector.expectation_with_simulation(circuit, runtime_profile: :cpu_compiled)
      assert fallback.state_backend == :portable
      assert fallback.evolution_path == :real_pauli_z
      System.put_env(key, "1")
      {_, compiled} = StateVector.expectation_with_simulation(circuit, runtime_profile: :cpu_compiled)
      assert compiled.state_backend == :compiled
      assert compiled.evolution_path == :complex
      assert compiled.cache_status == :miss
      {_, cached} = StateVector.expectation_with_simulation(circuit, runtime_profile: :cpu_compiled)
      assert cached.state_backend == :compiled
      assert cached.cache_status == :hit
    end

    test "a forced availability override cannot conjure a missing CUDA device" do
      if Map.get(EXLA.Client.get_supported_platforms(), :cuda, 0) <= 0 do
        key = "NXQ_PROFILE_NVIDIA_GPU_COMPILED_AVAILABLE"
        original = System.get_env(key)
        on_exit(fn -> if original, do: System.put_env(key, original), else: System.delete_env(key) end)
        System.put_env(key, "1")
        circuit = [qubits: 1] |> Circuit.new() |> add(:h, [0])
        circuit = %{circuit | measurement: %{observable: :pauli_z, wire: 0}}

        {_, facts} =
          StateVector.expectation_with_simulation(circuit,
            runtime_profile: :nvidia_gpu_compiled,
            cache_evolved_state: false
          )

        assert facts.state_backend == :portable
        assert facts.evolution_path == :real_pauli_z
      end
    end

    test "long CNOT chains use scalar masks and match an independent state" do
      circuit =
        Enum.reduce(1..30, [qubits: 5] |> Circuit.new() |> add(:h, [4]), fn i, acc ->
          add(acc, :cnot, [rem(i, 5), rem(i + 2, 5)])
        end)

      actual = circuit |> CompiledEvolution.evolve(compiler: EXLA, client: :host) |> Nx.backend_transfer(Nx.BinaryBackend)
      expected = Float64Path.evolve(circuit)
      assert Nx.to_number(Nx.reduce_max(Nx.abs(Nx.subtract(actual, expected)))) < 1.0e-6

      masks = {Nx.tensor(1, type: :s64), Nx.tensor(4, type: :s64)}

      %{mlir_module: ir} =
        EXLA.to_mlir_module(&CompiledEvolution.execute/3, [Nx.tensor(0), {masks}, [plan: [:cnot], size: 32]],
          client: :host,
          cache: false
        )

      assert ir =~ "stablehlo.iota"
      assert ir =~ "stablehlo.gather"
      signature = ir |> String.split("\n") |> Enum.find(&String.contains?(&1, "func.func public @main"))
      assert length(Regex.scan(~r/%arg\d+: tensor<i64>/, signature)) == 2
      refute signature =~ "tensor<32xi64>"
    end

    test "unsupported gates keep an explicit error" do
      circuit = [qubits: 2] |> Circuit.new() |> add(:swap, [0, 1])

      assert_raise ArgumentError, ~r/compiled evolution does not support gate :swap/, fn ->
        CompiledEvolution.evolve(circuit, compiler: EXLA, client: :host)
      end
    end

    test "EXLA executes the plan and retains the state on its host backend" do
      circuit = [qubits: 2] |> Circuit.new() |> add(:h, [1]) |> add(:cnot, [1, 0]) |> add(:rz, [0], theta: 0.72)
      actual = CompiledEvolution.evolve(circuit, compiler: EXLA, client: :host)
      assert actual.data.__struct__ == EXLA.Backend
      expected = Float64Path.evolve(circuit)

      assert Nx.to_number(Nx.reduce_max(Nx.abs(Nx.subtract(Nx.backend_transfer(actual, Nx.BinaryBackend), expected)))) <
               1.0e-6
    end
  end
end
