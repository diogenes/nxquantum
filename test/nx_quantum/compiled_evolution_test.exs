defmodule NxQuantum.CompiledEvolutionTest do
  use ExUnit.Case, async: false

  alias Nx.Defn.Evaluator
  alias NxQuantum.Adapters.Simulators.StateVector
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
    circuit = [qubits: 1] |> Circuit.new() |> add(:ry, [0], theta: 0.7)
    circuit = %{circuit | measurement: %{observable: :pauli_z, wire: 0}}

    {value, facts} =
      StateVector.expectation_with_simulation(circuit, runtime_profile: :cpu_portable, cache_evolved_state: false)

    assert facts.evolution_path == :real_pauli_z
    assert facts.state_backend == :portable
    assert_in_delta Nx.to_number(value), :math.cos(0.7), 1.0e-6
  end

  if Code.ensure_loaded?(EXLA) do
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
