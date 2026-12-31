if Code.ensure_loaded?(EXLA) do
  defmodule NxQuantum.FusionCompiledIntegrationTest do
    use ExUnit.Case, async: false

    alias NxQuantum.Adapters.Simulators.StateVector
    alias NxQuantum.Adapters.Simulators.StateVector.CompiledEvolution
    alias NxQuantum.Adapters.Simulators.StateVector.CompiledProgramCache
    alias NxQuantum.Adapters.Simulators.StateVector.MatrixLibrary
    alias NxQuantum.Circuit
    alias NxQuantum.GateOperation

    defp add(circuit, name, wires, params \\ []) do
      Circuit.add_gate(circuit, GateOperation.new(name, wires, params))
    end

    # This test deliberately observes the internal bounded cache key to verify
    # that selected-profile calls actually use the tagged fusion program.
    defp cached_plans do
      :nxq_compiled_program_cache
      |> :ets.tab2list()
      |> Enum.map(fn {{:evolution, {:c, 64}, plan, _size, _templates, _opts}, _program, _sequence} -> plan end)
    end

    setup do
      assert {:ok, _} = Application.ensure_all_started(:exla)
      CompiledProgramCache.reset()
      on_exit(&CompiledProgramCache.reset/0)
      :ok
    end

    test "native host selects long dense block, keeps coefficients dynamic, and keys CNOT orientation" do
      builder = fn theta, reversed? ->
        circuit =
          1..62
          |> Enum.reduce(Circuit.new(qubits: 16), fn _, acc -> add(acc, :x, [15]) end)
          |> add(:ry, [15], theta: theta)

        wires = if reversed?, do: [0, 15], else: [15, 0]
        circuit |> add(:cnot, wires) |> Map.put(:measurement, %{observable: :pauli_z, wire: 0})
      end

      for theta <- [0.27, 0.81] do
        circuit = builder.(theta, false)

        {value, facts} =
          StateVector.expectation_with_simulation(circuit, runtime_profile: :cpu_compiled, cache_evolved_state: false)

        assert facts.state_backend == :compiled
        assert facts.evolution_path == :complex
        assert facts.cache_status == :bypass
        assert Nx.type(value) == {:f, 32}
        assert_in_delta Nx.to_number(value), :math.cos(theta), 1.0e-6

        assert [{:fused, [%{kind: :dense, wires: [0, 15], steps: steps}]}] = cached_plans()
        assert length(steps) == 64
        assert CompiledProgramCache.size() == 1
      end

      {reversed, facts} =
        StateVector.expectation_with_simulation(builder.(0.81, true),
          runtime_profile: :cpu_compiled,
          cache_evolved_state: false
        )

      assert facts.state_backend == :compiled
      assert_in_delta Nx.to_number(reversed), 1.0, 1.0e-6
      assert CompiledProgramCache.size() == 2
      assert Enum.all?(cached_plans(), &match?({:fused, _}, &1))
    end

    test "eligible host fusion stays f32-only while precise f64 shares a separate cache namespace" do
      theta = 0.1234567890123456

      circuit =
        1..62
        |> Enum.reduce(Circuit.new(qubits: 16), fn _, acc -> add(acc, :x, [15]) end)
        |> add(:ry, [15], theta: theta)
        |> add(:cnot, [15, 0])
        |> Map.put(:measurement, %{observable: :pauli_z, wire: 0})

      {f32, _} =
        StateVector.expectation_with_simulation(circuit, runtime_profile: :cpu_compiled, cache_evolved_state: false)

      {f64, facts} = StateVector.expectation_with_simulation(circuit, runtime_profile: :cpu_compiled, precision: :f64)
      assert Nx.type(f32) == {:f, 32}
      assert Nx.type(f64) == {:f, 64}
      assert facts.state_backend == :compiled
      assert facts.cache_status == :bypass
      assert_in_delta Nx.to_number(f32), :math.cos(theta), 1.0e-6
      assert_in_delta Nx.to_number(f64), :math.cos(theta), 1.0e-12

      keys = Enum.map(:ets.tab2list(:nxq_compiled_program_cache), &elem(&1, 0))
      assert Enum.any?(keys, fn key -> match?({:evolution, {:c, 64}, {:fused, _}, _, _, _}, key) end)

      assert Enum.any?(keys, fn
               {:evolution, {:c, 128}, plan, _, _, _} -> is_list(plan) and length(plan) == 64
               _ -> false
             end)

      assert Enum.any?(keys, fn key -> match?({:f64_expectations, _, _, _}, key) end)
      assert CompiledProgramCache.size() == 3
    end

    test "native host selects long diagonal run with correct phase and actual compiled backend" do
      theta = 0.713

      circuit =
        1..63
        |> Enum.reduce(add(Circuit.new(qubits: 18), :h, [17]), fn _, acc ->
          add(acc, :z, [17])
        end)
        |> add(:rz, [17], theta: theta)

      circuit = %{circuit | measurement: %{observable: :pauli_y, wire: 17}}

      {value, facts} =
        StateVector.expectation_with_simulation(circuit, runtime_profile: :cpu_compiled, cache_evolved_state: false)

      assert facts.state_backend == :compiled
      assert facts.evolution_path == :complex
      assert_in_delta Nx.to_number(value), -:math.sin(theta), 1.0e-6
      assert [{:fused, [%{kind: :dense, steps: [_]}, %{kind: :diagonal, steps: steps}]}] = cached_plans()
      assert length(steps) == 64
    end

    test "selected noncommuting dense and diagonal blocks agree with the original unfused native executor" do
      wires = [0, 1, 14, 15]

      dense =
        Enum.reduce(0..71, Circuit.new(qubits: 16), fn index, acc ->
          wire = Enum.at(wires, rem(index, 4))
          theta = 0.2 * :math.sin(index * 0.37)

          case rem(index, 4) do
            0 -> add(acc, :cnot, [wire, Enum.at(wires, rem(index + 3, 4))])
            1 -> add(acc, :rx, [wire], theta: theta)
            2 -> add(acc, :ry, [wire], theta: theta)
            3 -> add(acc, :h, [wire])
          end
        end)

      circuit =
        Enum.reduce(0..79, dense, fn index, acc ->
          add(acc, :rz, [Enum.at(wires, rem(index, 4))], theta: 0.03 * index)
        end)

      {plan, inputs} =
        circuit.operations
        |> Enum.map(fn
          %GateOperation{name: :cnot, wires: [control, target]} ->
            {:cnot, {Nx.tensor(Bitwise.bsl(1, control), type: :s64), Nx.tensor(Bitwise.bsl(1, target), type: :s64)}}

          %GateOperation{wires: [wire]} = op ->
            coefficients = MatrixLibrary.single_qubit_gate_coefficients(op)
            coefficients = Map.new(coefficients, fn {key, value} -> {key, Nx.as_type(value, {:c, 64})} end)
            {{:single, MatrixLibrary.single_qubit_layout_plan(wire, 16)}, coefficients}
        end)
        |> Enum.unzip()

      inputs = List.to_tuple(inputs)
      zero = Nx.tensor(0)

      legacy =
        Nx.Defn.compile(
          &CompiledEvolution.execute/3,
          [Nx.to_template(zero), Nx.to_template(inputs), [plan: plan, size: 65_536]],
          compiler: EXLA,
          client: :host,
          cache: false
        )

      expected = zero |> legacy.(inputs) |> Nx.backend_transfer(Nx.BinaryBackend)
      actual = circuit |> CompiledEvolution.evolve(compiler: EXLA, client: :host) |> Nx.backend_transfer(Nx.BinaryBackend)
      assert Nx.to_number(Nx.reduce_max(Nx.abs(Nx.subtract(actual, expected)))) <= 1.0e-6
      assert [{:fused, blocks}] = cached_plans()
      assert Enum.map(blocks, &{&1.kind, length(&1.steps)}) == [{:dense, 72}, {:diagonal, 80}]
    end

    test "wide but shallow circuit retains legacy dynamic CNOT key and actual native state" do
      for wires <- [[15, 0], [0, 15]] do
        circuit = [qubits: 16] |> Circuit.new() |> add(:x, [15]) |> add(:cnot, wires)
        state = CompiledEvolution.evolve(circuit, compiler: EXLA, client: :host)

        assert match?(%{__struct__: EXLA.Backend}, state.data)
        assert Nx.type(state) == {:c, 64}
        state = Nx.backend_transfer(state, Nx.BinaryBackend)
        basis = if wires == [15, 0], do: 32_769, else: 32_768
        assert_in_delta Nx.to_number(Nx.abs(state[basis])), 1.0, 1.0e-6
        assert CompiledProgramCache.size() == 1
        assert [plan] = cached_plans()
        assert is_list(plan)
        refute match?({:fused, _}, plan)
      end
    end
  end
end
