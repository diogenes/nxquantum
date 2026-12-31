defmodule NxQuantum.F64VectorizedSweepTest do
  use ExUnit.Case, async: true

  alias NxQuantum.Adapters.Simulators.StateVector
  alias NxQuantum.Adapters.Simulators.StateVector.Float64Path
  alias NxQuantum.Circuit
  alias NxQuantum.Estimator
  alias NxQuantum.GateOperation
  alias NxQuantum.Gates
  alias NxQuantum.TestSupport.DenseReference

  test "native adapter executes homogeneous circuits on a real vectorized axis in input order" do
    angles = [0.123_456_789_012_345, 0.901_234_567_890_123, 0.123_456_789_012_345]
    circuits = Enum.map(angles, &measured/1)

    Nx.with_default_backend(Nx.BinaryBackend, fn ->
      assert {:ok, states} = Float64Path.vectorized_state(circuits)
      assert states.vectorized_axes == [sweep: 3]
      assert Nx.type(states) == {:c, 128}
      assert Nx.shape(states) == {8}
      expected_states = circuits |> Enum.map(&Float64Path.evolve/1) |> Nx.stack()
      delta = states |> Nx.devectorize(keep_names: false) |> Nx.subtract(expected_states) |> Nx.abs() |> Nx.reduce_max()
      assert_in_delta Nx.to_number(delta), 0.0, 1.0e-12

      assert {:ok, result} = StateVector.vectorized_expectations(circuits, precision: :f64)
      assert Nx.type(result) == {:f, 64}
      assert Nx.shape(result) == {3}
      assert result.vectorized_axes == []
      oracle = Enum.map(circuits, &dense_expectation/1)

      result
      |> Nx.to_flat_list()
      |> Enum.zip(oracle)
      |> Enum.each(fn {actual, expected} -> assert_in_delta actual, expected, 1.0e-12 end)
    end)
  end

  test "native adapter declines heterogeneous, over-budget or mismatched measurement rows" do
    circuit = measured(0.3)
    other = %{circuit | measurement: %{observable: :pauli_x, wire: 0}}
    assert :unsupported = StateVector.vectorized_expectations([circuit, other], precision: :f64)
    assert :unsupported = StateVector.vectorized_expectations([circuit, Gates.x(circuit, 0)], precision: :f64)
    large = %{Circuit.new(qubits: 20) | measurement: %{observable: :pauli_z, wire: 0}}
    assert :unsupported = StateVector.vectorized_expectations(List.duplicate(large, 5), precision: :f64)
  end

  test "explicit vectorized sweep handles arbitrary scalar builders once and falls back for different circuits" do
    params = Nx.tensor([0.25, 0.5, 0.75], type: :f64)
    caller = self()

    builder = fn theta ->
      value = Nx.to_number(theta)
      send(caller, {:built, value})
      if value > 0.4, do: Gates.x(measured(value), 0), else: measured(value)
    end

    assert {:ok, vectorized} =
             Estimator.batched_expectation(builder, params, precision: :f64, batch_evolution: :vectorized)

    for value <- Nx.to_flat_list(params) do
      assert_receive {:built, actual}
      assert actual == value
    end

    refute_received {:built, _}
    assert {:ok, scalar} = Estimator.batched_expectation(builder, params, precision: :f64)
    assert Nx.to_flat_list(vectorized) == Nx.to_flat_list(scalar)
  end

  defmodule SweepProbe do
    @moduledoc false
    def expectation(_circuit, _opts), do: Nx.tensor(0.25, type: :f64)

    def vectorized_expectations(circuits, opts) do
      send(self(), {:vectorized, length(circuits), Keyword.get(opts, :precision)})
      {:ok, Nx.tensor([0.1, 0.2], type: :f64)}
    end
  end

  defmodule MalformedProbe do
    @moduledoc false
    def expectation(_circuit, _opts), do: Nx.tensor(0.25)
    def vectorized_expectations(_circuits, _opts), do: {:ok, Nx.tensor([0.1], type: :f32)}
  end

  test "optional port capability is invoked only on explicit deterministic f64 opt-in" do
    params = Nx.tensor([0.25, 0.5], type: :f64)
    builder = fn theta -> measured(Nx.to_number(theta)) end

    assert {:ok, result} =
             Estimator.batched_expectation(builder, params,
               simulator: SweepProbe,
               backend_opts: [precision: :f64],
               batch_evolution: :vectorized
             )

    assert_receive {:vectorized, 2, :f64}
    assert Nx.to_flat_list(result) == [0.1, 0.2]
    assert {:ok, _} = Estimator.batched_expectation(builder, params, precision: :f64, simulator: SweepProbe)
    refute_received {:vectorized, _, _}
  end

  test "malformed vector callback result is a typed error, not scalar fallback" do
    params = Nx.tensor([0.25, 0.5], type: :f64)

    assert {:error, %{code: :invalid_vectorized_sweep_result}} =
             Estimator.batched_expectation(fn theta -> measured(Nx.to_number(theta)) end, params,
               precision: :f64,
               simulator: MalformedProbe,
               batch_evolution: :vectorized
             )
  end

  test "parallel, stochastic and custom scalar adapters preserve scalar execution" do
    params = Nx.tensor([0.25, 0.5], type: :f64)
    builder = fn theta -> measured(Nx.to_number(theta)) end

    assert {:ok, parallel} =
             Estimator.batched_expectation(builder, params,
               precision: :f64,
               simulator: SweepProbe,
               batch_evolution: :vectorized,
               parallel: true,
               max_concurrency: 2
             )

    assert Nx.to_flat_list(parallel) == [0.25, 0.25]
    refute_received {:vectorized, _, _}

    assert {:ok, stochastic} =
             Estimator.batched_expectation(builder, params,
               precision: :f64,
               simulator: SweepProbe,
               batch_evolution: :vectorized,
               noise: [depolarizing: 0.1]
             )

    assert Nx.type(stochastic) == {:f, 32}
    refute_received {:vectorized, _, _}
  end

  defmodule DecliningProbe do
    @moduledoc false
    def expectation(_circuit, _opts), do: Nx.tensor(0.5, type: :f64)
    def vectorized_expectations(_circuits, _opts), do: :unsupported
  end

  defmodule FaultingProbe do
    @moduledoc false
    def expectation(_circuit, _opts), do: Nx.tensor(0.5, type: :f64)
    def vectorized_expectations(_circuits, _opts), do: raise("vector calculation fault")
  end

  test "optional capability decline reuses builders, but actual computation faults are not swallowed" do
    params = Nx.tensor([0.25, 0.5], type: :f64)
    caller = self()

    builder = fn theta ->
      send(caller, {:built, Nx.to_number(theta)})
      measured(Nx.to_number(theta))
    end

    assert {:ok, result} =
             Estimator.batched_expectation(builder, params,
               precision: :f64,
               simulator: DecliningProbe,
               batch_evolution: :vectorized
             )

    assert Nx.to_flat_list(result) == [0.5, 0.5]
    assert_receive {:built, 0.25}
    assert_receive {:built, 0.5}
    refute_received {:built, _}

    assert_raise RuntimeError, "vector calculation fault", fn ->
      Estimator.batched_expectation(builder, params,
        precision: :f64,
        simulator: FaultingProbe,
        batch_evolution: :vectorized
      )
    end
  end

  test "vectorized preparation preserves typed first error and one call per row" do
    params = Nx.tensor([0.25, 0.5], type: :f64)
    caller = self()

    builder = fn theta ->
      value = Nx.to_number(theta)
      send(caller, {:built, value})
      %{measured(value) | measurement: %{observable: :pauli_z, wire: if(value < 0.3, do: 4, else: 5)}}
    end

    assert {:error, %{code: :measurement_wire_out_of_range, wire: 4}} =
             Estimator.batched_expectation(builder, params, precision: :f64, batch_evolution: :vectorized)

    assert_receive {:built, 0.25}
    assert_receive {:built, 0.5}
    refute_received {:built, _}
  end

  if Code.ensure_loaded?(EXLA.Backend) do
    test "actual process-default EXLA host computes the vectorized f64 sweep" do
      assert {:ok, _} = Application.ensure_all_started(:exla)
      circuits = Enum.map([0.2, 0.4, 0.6], &measured/1)

      Nx.with_default_backend({EXLA.Backend, client: :host}, fn ->
        assert {:ok, states} = Float64Path.vectorized_state(circuits)
        assert states.vectorized_axes == [sweep: 3]
        assert states.data.__struct__ == EXLA.Backend
        assert {:ok, result} = StateVector.vectorized_expectations(circuits, precision: :f64)
        expected = Enum.map(circuits, fn c -> Nx.to_number(StateVector.expectation(c, precision: :f64)) end)

        result
        |> Nx.to_flat_list()
        |> Enum.zip(expected)
        |> Enum.each(fn {actual, scalar} -> assert_in_delta actual, scalar, 1.0e-12 end)
      end)
    end
  end

  test "homogeneous built-in facade agrees with independent dense oracle and calls builder once" do
    angles = [0.123_456_789_012_345, 0.901_234_567_890_123, 0.123_456_789_012_345]
    caller = self()

    builder = fn theta ->
      angle = Nx.to_number(theta)
      send(caller, {:built, angle})
      measured(angle)
    end

    assert {:ok, result} =
             Estimator.batched_expectation(builder, Nx.tensor(angles, type: :f64),
               precision: :f64,
               batch_evolution: :vectorized
             )

    assert Nx.type(result) == {:f, 64}

    for angle <- angles do
      assert_receive {:built, actual}
      assert actual == angle
    end

    refute_received {:built, _}
    expected = Enum.map(angles, fn angle -> dense_expectation(measured(angle)) end)

    result
    |> Nx.to_flat_list()
    |> Enum.zip(expected)
    |> Enum.each(fn {actual, reference} -> assert_in_delta actual, reference, 1.0e-12 end)
  end

  test "a later preparation error does not hide an earlier scalar computation fault" do
    params = Nx.tensor([0.25, 0.5], type: :f64)
    caller = self()

    builder = fn theta ->
      value = Nx.to_number(theta)
      send(caller, {:built, value})

      if value < 0.3 do
        Circuit.add_gate(measured(value), GateOperation.new(:swap, [0, 1]))
      else
        %{measured(value) | measurement: %{observable: :pauli_z, wire: 4}}
      end
    end

    assert_raise ArgumentError, ~r/does not support gate :swap/, fn ->
      Estimator.batched_expectation(builder, params, precision: :f64, batch_evolution: :vectorized)
    end

    assert_receive {:built, 0.25}
    assert_receive {:built, 0.5}
    refute_received {:built, _}
  end

  defp dense_expectation(circuit) do
    state =
      circuit.qubits
      |> DenseReference.unitary(circuit.operations)
      |> Nx.slice_along_axis(0, 1, axis: 1)
      |> Nx.squeeze(axes: [1])

    %{observable: pauli, wire: wire} = circuit.measurement
    gate = %{pauli_x: :x, pauli_y: :y, pauli_z: :z}[pauli]
    matrix = DenseReference.unitary(circuit.qubits, [GateOperation.new(gate, [wire])])
    state |> Nx.conjugate() |> Nx.multiply(Nx.dot(matrix, state)) |> Nx.sum() |> Nx.real() |> Nx.to_number()
  end

  defp measured(theta) do
    c =
      [qubits: 3]
      |> Circuit.new()
      |> Gates.h(2)
      |> Gates.rx(0, theta: theta)
      |> Gates.cnot(control: 2, target: 0)
      |> Gates.ry(1, theta: theta + 0.12)
      |> Gates.rz(0, theta: theta - 0.03)
      |> Gates.cnot(control: 1, target: 0)
      |> Gates.y(2)

    %{c | measurement: %{observable: :pauli_y, wire: 0}}
  end
end
