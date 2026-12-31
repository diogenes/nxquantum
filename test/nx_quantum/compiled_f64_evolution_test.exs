defmodule NxQuantum.CompiledF64EvolutionTest do
  use ExUnit.Case, async: false

  alias Nx.Defn.Evaluator
  alias NxQuantum.Adapters.Simulators.StateVector
  alias NxQuantum.Adapters.Simulators.StateVector.CompiledEvolution
  alias NxQuantum.Adapters.Simulators.StateVector.CompiledProgramCache
  alias NxQuantum.Adapters.Simulators.StateVector.Float64Path
  alias NxQuantum.Circuit
  alias NxQuantum.Estimator
  alias NxQuantum.GateOperation
  alias NxQuantum.TestSupport.DenseReference

  defp add(circuit, name, wires, params \\ []), do: Circuit.add_gate(circuit, GateOperation.new(name, wires, params))

  test "compiled evaluator preserves true f64 coefficients and complex128 state" do
    for theta <- [0.3219876543210987, 1_000_000.123456789], type <- [:f64, :f32] do
      angle = Nx.tensor(theta, type: type)
      circuit = [qubits: 2] |> Circuit.new() |> add(:h, [1]) |> add(:ry, [0], theta: angle) |> add(:cnot, [1, 0])
      compiled = CompiledEvolution.evolve(circuit, precision: :f64, compiler: Evaluator)
      expected = Float64Path.evolve(circuit)
      assert Nx.type(compiled) == {:c, 128}
      assert Nx.to_number(Nx.reduce_max(Nx.abs(Nx.subtract(compiled, expected)))) < 1.0e-12
    end
  end

  test "portable explicit f64 mode preserves actual fallback dtype" do
    circuit = %{Circuit.new() | measurement: %{observable: :pauli_z, wire: 0}}
    {result, facts} = StateVector.expectation_with_simulation(circuit, precision: :f64, runtime_profile: :cpu_portable)
    assert Nx.type(result) == {:f, 64}
    assert facts.state_backend == :portable
  end

  test "gate-free and CNOT-only plans cannot reuse f32 executable as f64" do
    CompiledProgramCache.reset()

    for circuit <- [Circuit.new(qubits: 2), [qubits: 2] |> Circuit.new() |> add(:cnot, [1, 0])] do
      a = CompiledEvolution.evolve(circuit, compiler: Evaluator)
      b = CompiledEvolution.evolve(circuit, compiler: Evaluator, precision: :f64)
      assert Nx.type(a) == {:c, 64}
      assert Nx.type(b) == {:c, 128}
    end

    assert CompiledProgramCache.size() == 4
  end

  if Code.ensure_loaded?(EXLA) do
    setup_all do
      {:ok, _} = Application.ensure_all_started(:exla)
      :ok
    end

    test "public f64 estimator executes on selected EXLA host and matches dense oracle" do
      theta = 0.1234567890123456

      circuit =
        [qubits: 3]
        |> Circuit.new()
        |> add(:h, [2])
        |> add(:x, [0])
        |> add(:y, [1])
        |> add(:z, [2])
        |> add(:rx, [1], theta: theta)
        |> add(:ry, [0], theta: theta + 0.1)
        |> add(:rz, [2], theta: theta + 0.3)
        |> add(:cnot, [2, 0])
        |> add(:cnot, [0, 1])

      specs =
        for wire <- [2, 0, 1], observable <- [:pauli_y, :pauli_z, :pauli_x], do: %{wire: wire, observable: observable}

      assert {:ok, result} = Estimator.run(circuit, precision: :f64, runtime_profile: :cpu_compiled, observables: specs)
      assert result.metadata.simulation.state_backend == :compiled
      assert result.metadata.simulation.evolution_path == :complex
      assert result.metadata.strategy_observability.cache_status == :bypass
      assert Nx.type(result.values) == {:f, 64}
      assert result.values.data.__struct__ == EXLA.Backend
      assert result.values.data.buffer.client_name == :host

      state =
        3 |> DenseReference.unitary(circuit.operations) |> Nx.slice_along_axis(0, 1, axis: 1) |> Nx.squeeze(axes: [1])

      for {spec, actual} <- Enum.zip(specs, Nx.to_flat_list(result.values)) do
        gate = %{pauli_x: :x, pauli_y: :y, pauli_z: :z}[spec.observable]
        matrix = DenseReference.unitary(3, [GateOperation.new(gate, [spec.wire])])

        expected =
          state |> Nx.conjugate() |> Nx.multiply(Nx.dot(matrix, state)) |> Nx.sum() |> Nx.real() |> Nx.to_number()

        assert_in_delta actual, expected, 1.0e-12
      end

      measured = %{circuit | measurement: hd(specs)}
      {scalar, facts} = StateVector.expectation_with_simulation(measured, precision: :f64, runtime_profile: :cpu_compiled)
      assert Nx.type(scalar) == {:f, 64}
      assert facts.state_backend == :compiled
      assert_in_delta Nx.to_number(scalar), Nx.to_number(result.values[0]), 1.0e-12
    end

    test "native f64 reference agreement and compiled reuse across changed angles and masks" do
      CompiledProgramCache.reset()

      for seed <- [13, 29, 73], qubits <- [1, 4, 10] do
        {ops, _} =
          Enum.map_reduce(1..12, :rand.seed_s(:exsss, {seed, qubits, 1}), fn i, rng ->
            {wire1, rng} = :rand.uniform_s(qubits, rng)
            {theta, rng} = :rand.uniform_s(rng)
            wire = wire1 - 1

            op =
              case rem(i, 4) do
                0 -> GateOperation.new(:h, [wire])
                1 -> GateOperation.new(:rx, [wire], theta: theta)
                2 -> GateOperation.new(:rz, [wire], theta: theta)
                _ when qubits > 1 -> GateOperation.new(:cnot, [wire, rem(wire + 1, qubits)])
                _ -> GateOperation.new(:y, [wire])
              end

            {op, rng}
          end)

        circuit = Enum.reduce(ops, Circuit.new(qubits: qubits), &Circuit.add_gate(&2, &1))
        compiled = CompiledEvolution.evolve(circuit, precision: :f64, compiler: EXLA, client: :host)
        assert Nx.type(compiled) == {:c, 128}
        assert compiled.data.buffer.client_name == :host
        expected = Float64Path.evolve(circuit)

        assert Nx.to_number(Nx.reduce_max(Nx.abs(Nx.subtract(Nx.backend_transfer(compiled, Nx.BinaryBackend), expected)))) <
                 1.0e-12
      end

      CompiledProgramCache.reset()

      for {theta, control, target} <- [{0.1234567890123456, 2, 0}, {0.7890123456789012, 0, 2}] do
        circuit =
          [qubits: 3] |> Circuit.new() |> add(:h, [2]) |> add(:ry, [0], theta: theta) |> add(:cnot, [control, target])

        actual = CompiledEvolution.evolve(circuit, precision: :f64, compiler: EXLA, client: :host)

        assert Nx.to_number(
                 Nx.reduce_max(
                   Nx.abs(Nx.subtract(Nx.backend_transfer(actual, Nx.BinaryBackend), Float64Path.evolve(circuit)))
                 )
               ) < 1.0e-12

        assert CompiledProgramCache.size() == 1
      end
    end

    test "f64 compiled state and Pauli program use bounded cache, not upstream global program cache" do
      CompiledProgramCache.reset()
      before = :ets.info(:"Elixir.EXLA.Defn.LockedCache", :size)

      for theta <- [0.11, 0.22, 0.33] do
        circuit = [qubits: 5] |> Circuit.new() |> add(:h, [3]) |> add(:rx, [4], theta: theta) |> add(:cnot, [4, 0])
        specs = [%{observable: :pauli_y, wire: 4}, %{observable: :pauli_z, wire: 0}]
        opts = [compiler: EXLA, client: :host]

        actual =
          circuit
          |> CompiledEvolution.evolve(Keyword.put(opts, :precision, :f64))
          |> CompiledEvolution.f64_expectations(specs, 5, opts)

        assert Nx.type(actual) == {:f, 64}
        assert actual.data.buffer.client_name == :host
        assert CompiledProgramCache.size() == 2
      end

      assert :ets.info(:"Elixir.EXLA.Defn.LockedCache", :size) == before
    end

    test "native empty and CNOT-only state plans keep precision namespaces separate" do
      CompiledProgramCache.reset()

      for circuit <- [Circuit.new(qubits: 2), [qubits: 2] |> Circuit.new() |> add(:cnot, [1, 0])] do
        f32 = CompiledEvolution.evolve(circuit, compiler: EXLA, client: :host)
        f64 = CompiledEvolution.evolve(circuit, compiler: EXLA, client: :host, precision: :f64)
        assert Nx.type(f32) == {:c, 64}
        assert Nx.type(f64) == {:c, 128}
        assert f32.data.buffer.client_name == :host
        assert f64.data.buffer.client_name == :host
      end

      assert CompiledProgramCache.size() == 4
    end

    test "selected f64 adapter wrapper does not populate upstream EXLA cache" do
      CompiledProgramCache.reset()
      before = :ets.info(:"Elixir.EXLA.Defn.LockedCache", :size)

      for theta <- [0.9, 0.8] do
        circuit = [qubits: 5] |> Circuit.new() |> add(:h, [3]) |> add(:rx, [4], theta: theta) |> add(:cnot, [4, 0])
        specs = [%{observable: :pauli_y, wire: 4}, %{observable: :pauli_z, wire: 0}]

        {actual, facts} =
          StateVector.expectations_with_simulation(circuit, specs, precision: :f64, runtime_profile: :cpu_compiled)

        assert facts.state_backend == :compiled
        assert facts.cache_status == :bypass
        assert actual.data.buffer.client_name == :host
        assert Nx.type(actual) == {:f, 64}
        assert CompiledProgramCache.size() == 2
      end

      assert :ets.info(:"Elixir.EXLA.Defn.LockedCache", :size) == before
    end

    test "vectorized option preserves explicitly selected compiled profile" do
      Nx.with_default_backend(Nx.BinaryBackend, fn ->
        builder = fn theta ->
          circuit = [qubits: 2] |> Circuit.new() |> add(:ry, [0], theta: theta) |> add(:cnot, [0, 1])
          %{circuit | measurement: %{observable: :pauli_z, wire: 1}}
        end

        params = Nx.tensor([0.23, 0.73], type: :f64)
        circuits = Enum.map(Nx.to_flat_list(params), builder)

        assert :unsupported =
                 StateVector.vectorized_expectations(circuits, precision: :f64, runtime_profile: :cpu_compiled)

        CompiledProgramCache.reset()

        assert {:ok, actual} =
                 Estimator.batched_expectation(builder, params,
                   precision: :f64,
                   runtime_profile: :cpu_compiled,
                   batch_evolution: :vectorized
                 )

        assert Nx.type(actual) == {:f, 64}
        assert CompiledProgramCache.size() == 2

        for {value, theta} <- Enum.zip(Nx.to_flat_list(actual), Nx.to_flat_list(params)),
            do: assert_in_delta(value, :math.cos(theta), 1.0e-12)
      end)
    end

    test "missing CUDA device and invalid input retain f64 fallback/error semantics" do
      if Map.get(EXLA.Client.get_supported_platforms(), :cuda, 0) <= 0 do
        circuit = add(Circuit.new(), :ry, [0], theta: 0.3)
        measured = %{circuit | measurement: %{observable: :pauli_z, wire: 0}}

        {actual, facts} =
          StateVector.expectation_with_simulation(measured, precision: :f64, runtime_profile: :nvidia_gpu_compiled)

        assert facts.state_backend == :portable
        assert Nx.type(actual) == {:f, 64}
        assert_in_delta Nx.to_number(actual), :math.cos(0.3), 1.0e-12
      end

      invalid = [qubits: 2] |> Circuit.new() |> add(:swap, [0, 1])
      measured = %{invalid | measurement: %{observable: :bad, wire: 0}}

      assert_raise ArgumentError, ~r/supports the Pauli observables/, fn ->
        StateVector.expectation_with_simulation(measured, precision: :f64, runtime_profile: :cpu_compiled)
      end

      valid_measurement = %{invalid | measurement: %{observable: :pauli_z, wire: 0}}

      assert_raise ArgumentError, ~r/precision: :f64 does not support gate :swap/, fn ->
        StateVector.expectation_with_simulation(valid_measurement, precision: :f64, runtime_profile: :cpu_compiled)
      end
    end
  end
end
