defmodule NxQuantum.F64ObservableBatchTest do
  use ExUnit.Case, async: true

  alias NxQuantum.Circuit
  alias NxQuantum.Estimator
  alias NxQuantum.GateOperation
  alias NxQuantum.Gates
  alias NxQuantum.TestSupport.DenseReference

  test "f64 deterministic batches preserve non-rounded parameters, order and all Pauli observables" do
    Nx.with_default_backend(Nx.BinaryBackend, fn ->
      theta = 0.321_987_654_321_098_7

      circuit =
        [qubits: 3]
        |> Circuit.new()
        |> Gates.h(2)
        |> Gates.x(0)
        |> Gates.y(1)
        |> Gates.z(2)
        |> Gates.rx(0, theta: Nx.tensor(theta, type: :f64))
        |> Gates.ry(1, theta: theta + 0.4)
        |> Gates.rz(2, theta: theta + 0.1)
        |> Gates.cnot(control: 2, target: 0)
        |> Gates.cnot(control: 0, target: 1)

      specs = for wire <- [2, 0, 1], pauli <- [:pauli_y, :pauli_z, :pauli_x], do: %{observable: pauli, wire: wire}
      specs = specs ++ [hd(specs)]

      assert {:ok, result} = Estimator.run(circuit, observables: specs, precision: :f64)
      assert Nx.type(result.values) == {:f, 64}
      assert Nx.shape(result.values) == {length(specs)}
      assert result.metadata.observables == specs

      assert result.metadata.simulation == %{
               method: :state_vector,
               evolution_path: :complex,
               state_backend: :portable,
               expectation_path: :generic
             }

      assert result.metadata.strategy_observability.cache_status == :bypass

      state =
        circuit.qubits
        |> DenseReference.unitary(circuit.operations)
        |> Nx.slice_along_axis(0, 1, axis: 1)
        |> Nx.squeeze(axes: [1])

      specs
      |> Enum.zip(Nx.to_flat_list(result.values))
      |> Enum.each(fn {%{observable: pauli, wire: wire}, actual} ->
        gate = %{pauli_x: :x, pauli_y: :y, pauli_z: :z}[pauli]
        matrix = DenseReference.unitary(circuit.qubits, [GateOperation.new(gate, [wire])])

        expected =
          state |> Nx.conjugate() |> Nx.multiply(Nx.dot(matrix, state)) |> Nx.sum() |> Nx.real() |> Nx.to_number()

        assert_in_delta actual, expected, 1.0e-12
      end)
    end)
  end

  test "f64 RY parameter is not truncated to f32" do
    theta = 0.321_987_654_321_098_7
    circuit = Gates.ry(Circuit.new(), 0, theta: theta)
    assert {:ok, result} = Estimator.run(circuit, observables: [:pauli_z, :pauli_x], precision: :f64)
    [z, x] = Nx.to_flat_list(result.values)
    assert_in_delta z, :math.cos(theta), 1.0e-12
    assert_in_delta x, :math.sin(theta), 1.0e-12
  end

  test "nonempty f64 batches reject sampled and non-nil shots options" do
    circuit = Gates.h(Circuit.new(), 0)

    for shots <- [0, -1, :invalid, 10] do
      assert_raise ArgumentError, ~r/precision: :f64 does not support shots/, fn ->
        Estimator.run(circuit, observables: [:pauli_z], precision: :f64, shots: shots)
      end
    end
  end

  test "nested precision retains adapter precedence without falsely widening f32 output" do
    theta = 0.321_987_654_321_098_7
    circuit = Gates.ry(Circuit.new(), 0, theta: theta)

    assert {:ok, result} =
             Estimator.run(circuit, observables: [:pauli_z], precision: :f64, backend_opts: [precision: :f32])

    assert Nx.type(result.values) == {:f, 32}
    assert_in_delta Nx.to_number(result.values[0]), :math.cos(theta), 1.0e-6

    assert {:ok, nested_f64} = Estimator.run(circuit, observables: [:pauli_z], backend_opts: [precision: :f64])
    assert Nx.type(nested_f64.values) == {:f, 64}
    assert_in_delta Nx.to_number(nested_f64.values[0]), :math.cos(theta), 1.0e-12

    assert {:ok, default} = Estimator.run(circuit, observables: [:pauli_z])
    assert Nx.type(default.values) == {:f, 32}
  end

  defmodule PrecisionProbe do
    @moduledoc false
    def expectations(_circuit, specs, opts) do
      send(self(), {:received_precision, Keyword.get(opts, :precision)})
      Nx.tensor(List.duplicate(0.25, length(specs)), type: :f32)
    end
  end

  test "custom adapters retain nested option precedence and report actual f32 output" do
    circuit = Circuit.new()

    assert {:ok, result} =
             Estimator.run(circuit,
               observables: [:pauli_z],
               simulator: PrecisionProbe,
               precision: :f64,
               backend_opts: [precision: :f32]
             )

    assert_received {:received_precision, :f32}
    assert Nx.type(result.values) == {:f, 32}

    assert {:ok, requested_f64} =
             Estimator.run(circuit, observables: [:pauli_z], simulator: PrecisionProbe, precision: :f64)

    assert_received {:received_precision, :f64}
    assert Nx.type(requested_f64.values) == {:f, 32}
  end

  test "f64 batches reject an out-of-range wire" do
    assert_raise ArgumentError, ~r/in-range wire/, fn ->
      Estimator.run(Circuit.new(), observables: [%{observable: :pauli_z, wire: 1}], precision: :f64)
    end
  end

  test "f64 empty observables retain Nx version-dependent shape and dtype" do
    circuit = Circuit.new()

    if Version.match?(to_string(Application.spec(:nx, :vsn)), "~> 1.0.0") do
      assert_raise RuntimeError, ~r/cannot build empty tensor/, fn ->
        Estimator.run(circuit, observables: [], precision: :f64)
      end
    else
      assert {:ok, result} = Estimator.run(circuit, observables: [], precision: :f64)
      assert Nx.shape(result.values) == {0}
      assert Nx.type(result.values) == {:f, 64}
      assert result.metadata.simulation.evolution_path == nil
    end
  end
end
