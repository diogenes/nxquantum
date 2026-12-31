defmodule NxQuantum.Adapters.Simulators.StateVector.Float64Path do
  @moduledoc """
  Experimental complex128 state-vector path, used when `precision: :f64` is requested.

  It is self-contained: it builds gate matrices in complex128, evolves the state without
  the shared plan or evolved-state caches, and returns Pauli expectations as float64. The
  default `:f32` engine is not touched, so its outputs and digests do not change.

  Supported: `h`, `x`, `y`, `z`, `rx`, `ry`, `rz` on one wire, `cnot`, and the Pauli
  observables `:pauli_x`, `:pauli_y`, `:pauli_z`. Other gates and observables raise
  `ArgumentError` rather than falling back to float32.

  Bit convention matches the f32 engine: wire `w` is bit `w` of the basis index.
  """

  import Bitwise

  alias NxQuantum.Circuit
  alias NxQuantum.GateOperation

  @single_gates [:h, :x, :y, :z, :rx, :ry, :rz]
  @pauli_observables [:pauli_x, :pauli_y, :pauli_z]

  @doc "Evolves the circuit in complex128 and returns the final state."
  @spec evolve(Circuit.t()) :: Nx.Tensor.t()
  def evolve(%Circuit{qubits: qubits, operations: operations}) do
    size = 1 <<< qubits
    initial = Nx.tensor([1.0 | List.duplicate(0.0, size - 1)], type: {:c, 128})
    Enum.reduce(operations, initial, &apply_operation(&2, &1, qubits))
  end

  @doc "Returns the float64 expectation of a Pauli observable on `wire`."
  @spec expectation(Circuit.t(), atom(), non_neg_integer()) :: Nx.Tensor.t()
  def expectation(%Circuit{qubits: qubits} = circuit, observable, wire)
      when observable in @pauli_observables and is_integer(wire) and wire >= 0 and wire < qubits do
    {value, _state} = expectation_with_state(circuit, observable, wire)
    value
  end

  def expectation(_circuit, observable, _wire) do
    raise ArgumentError,
          "precision: :f64 supports the Pauli observables #{inspect(@pauli_observables)} only, got: #{inspect(observable)}"
  end

  @doc false
  @spec expectation_with_state(Circuit.t(), atom(), non_neg_integer()) :: {Nx.Tensor.t(), Nx.Tensor.t()}
  @spec expectation_with_state(Circuit.t(), atom(), non_neg_integer(), (Circuit.t() -> Nx.Tensor.t()), (Nx.Tensor.t(),
                                                                                                        atom(),
                                                                                                        non_neg_integer(),
                                                                                                        pos_integer() ->
                                                                                                          Nx.Tensor.t())) ::
          {Nx.Tensor.t(), Nx.Tensor.t()}
  def expectation_with_state(
        circuit,
        observable,
        wire,
        evolve_fun \\ &evolve/1,
        evaluate_fun \\ &expectation_from_state/4
      )

  def expectation_with_state(%Circuit{qubits: qubits} = circuit, observable, wire, evolve_fun, evaluate_fun)
      when observable in @pauli_observables and is_integer(wire) and wire >= 0 and wire < qubits do
    state = evolve_fun.(circuit)
    {evaluate_fun.(state, observable, wire, qubits), state}
  end

  def expectation_with_state(_circuit, observable, _wire, _evolve_fun, _evaluate_fun) do
    raise ArgumentError,
          "precision: :f64 supports the Pauli observables #{inspect(@pauli_observables)} only, got: #{inspect(observable)}"
  end

  @doc false
  @spec expectations_with_state(Circuit.t(), [map()]) :: {Nx.Tensor.t(), Nx.Tensor.t()}
  @spec expectations_with_state(Circuit.t(), [map()], (Circuit.t() -> Nx.Tensor.t()), (Nx.Tensor.t(),
                                                                                       [map()],
                                                                                       pos_integer() ->
                                                                                         Nx.Tensor.t())) ::
          {Nx.Tensor.t(), Nx.Tensor.t()}
  def expectations_with_state(
        %Circuit{} = circuit,
        observable_specs,
        evolve_fun \\ &evolve/1,
        evaluate_fun \\ &expectations_from_state/3
      ) do
    state = evolve_fun.(circuit)
    {evaluate_fun.(state, observable_specs, circuit.qubits), state}
  end

  @doc false
  @spec expectations_from_state(Nx.Tensor.t(), [map()], pos_integer()) :: Nx.Tensor.t()
  def expectations_from_state(state, observable_specs, qubits) do
    observable_specs
    |> Enum.map(fn %{observable: observable, wire: wire} -> expectation_from_state(state, observable, wire, qubits) end)
    |> Nx.stack()
  end

  @doc false
  @spec single_gate_coefficients(GateOperation.t()) :: map()
  def single_gate_coefficients(%GateOperation{name: name, params: params}) when name in @single_gates do
    Nx.with_default_backend(Nx.BinaryBackend, fn ->
      matrix = gate_matrix(name, params)
      %{g00: matrix[0][0], g01: matrix[0][1], g10: matrix[1][0], g11: matrix[1][1]}
    end)
  end

  @doc false
  @spec vectorized_expectations([Circuit.t()]) :: {:ok, Nx.Tensor.t()} | :unsupported
  def vectorized_expectations([%Circuit{} = first | _] = circuits) do
    case vectorized_state(circuits) do
      {:ok, evolved} ->
        %{observable: observable, wire: wire} = first.measurement
        values = evolved |> expectation_from_state(observable, wire, first.qubits) |> Nx.devectorize(keep_names: false)
        {:ok, values}

      :unsupported ->
        :unsupported
    end
  end

  def vectorized_expectations([]), do: :unsupported

  @doc false
  @spec vectorized_state([Circuit.t()]) :: {:ok, Nx.Tensor.t()} | :unsupported
  def vectorized_state([%Circuit{} = first | _] = circuits) do
    count = length(circuits)

    if eligible?(first, circuits, count) do
      size = 1 <<< first.qubits

      state =
        [1.0 | List.duplicate(0.0, size - 1)]
        |> Nx.tensor(type: {:c, 128})
        |> Nx.broadcast({count, size})
        |> Nx.vectorize(:sweep)

      evolved =
        circuits
        |> Enum.map(& &1.operations)
        |> Enum.zip()
        |> Enum.reduce(state, fn operations, acc -> apply_vectorized_operation(acc, operations, first.qubits) end)

      {:ok, evolved}
    else
      :unsupported
    end
  end

  def vectorized_state([]), do: :unsupported

  defp eligible?(first, circuits, count) do
    count in 2..4096 and first.qubits <= 20 and count * (1 <<< first.qubits) * 16 <= 64 * 1024 * 1024 and
      compatible_backend?() and valid_measurement?(first) and Enum.all?(circuits, &compatible?(first, &1))
  end

  defp compatible_backend? do
    case Nx.default_backend() do
      {Nx.BinaryBackend, _opts} -> true
      {backend, opts} -> backend == Module.concat(EXLA, Backend) and Keyword.get(opts, :client) == :host
    end
  end

  defp valid_measurement?(%Circuit{measurement: %{observable: observable, wire: wire}, qubits: qubits}) do
    observable in @pauli_observables and is_integer(wire) and wire >= 0 and wire < qubits
  end

  defp valid_measurement?(_), do: false

  defp compatible?(first, %Circuit{} = circuit) do
    first.qubits == circuit.qubits and first.measurement == circuit.measurement and
      length(first.operations) == length(circuit.operations) and
      Enum.all?(Enum.zip(first.operations, circuit.operations), fn {a, b} ->
        a.name == b.name and a.wires == b.wires and valid_operation?(b, circuit.qubits)
      end)
  end

  defp valid_operation?(%GateOperation{name: name, wires: [wire], params: params}, qubits) when name in @single_gates do
    wire >= 0 and wire < qubits and valid_params?(name, params)
  end

  defp valid_operation?(%GateOperation{name: :cnot, wires: [control, target], params: params}, qubits) do
    control >= 0 and target >= 0 and control < qubits and target < qubits and control != target and params == %{}
  end

  defp valid_operation?(_, _qubits), do: false

  defp valid_params?(name, %{theta: theta} = params) when name in [:rx, :ry, :rz] and map_size(params) == 1 do
    is_number(theta) or match?(%Nx.Tensor{shape: {}, vectorized_axes: []}, theta)
  end

  defp valid_params?(name, params) when name in [:h, :x, :y, :z], do: params == %{}
  defp valid_params?(_, _), do: false

  defp apply_vectorized_operation(state, operations, qubits) do
    case elem(operations, 0) do
      %GateOperation{name: :cnot, wires: [control, target]} ->
        apply_cnot(state, control, target, qubits)

      %GateOperation{name: name, wires: [wire], params: params} when name in [:h, :x, :y, :z] ->
        apply_single(state, wire, gate_matrix(name, params), qubits)

      %GateOperation{name: name, wires: [wire]} ->
        matrices =
          operations
          |> Tuple.to_list()
          |> Enum.map(fn op -> gate_matrix(name, op.params) end)
          |> Nx.stack()
          |> Nx.vectorize(:sweep)

        apply_single(state, wire, matrices, qubits)
    end
  end

  @doc false
  @spec expectation_from_state(Nx.Tensor.t(), atom(), non_neg_integer(), pos_integer()) :: Nx.Tensor.t()
  def expectation_from_state(state, observable, wire, qubits)
      when observable in @pauli_observables and is_integer(wire) and wire >= 0 and wire < qubits do
    applied = apply_single(state, wire, pauli_matrix(observable), qubits)

    state
    |> Nx.conjugate()
    |> Nx.multiply(applied)
    |> Nx.sum()
    |> Nx.real()
    |> Nx.as_type({:f, 64})
  end

  def expectation_from_state(_state, observable, _wire, _qubits) do
    raise ArgumentError,
          "precision: :f64 requires a supported Pauli observable and in-range wire, got: #{inspect(observable)}"
  end

  defp apply_operation(state, %GateOperation{name: name, wires: [wire], params: params}, qubits)
       when name in @single_gates do
    apply_single(state, wire, gate_matrix(name, params), qubits)
  end

  defp apply_operation(state, %GateOperation{name: :cnot, wires: [control, target]}, qubits) do
    apply_cnot(state, control, target, qubits)
  end

  defp apply_operation(_state, %GateOperation{name: name}, _qubits) do
    raise ArgumentError, "precision: :f64 does not support gate #{inspect(name)} yet"
  end

  defp apply_single(state, wire, matrix, qubits) do
    outer = 1 <<< (qubits - wire - 1)
    inner = 1 <<< wire
    shaped = Nx.reshape(state, {outer, 2, inner})
    a = Nx.slice_along_axis(shaped, 0, 1, axis: 1)
    b = Nx.slice_along_axis(shaped, 1, 1, axis: 1)

    out0 = Nx.add(Nx.multiply(a, matrix[0][0]), Nx.multiply(b, matrix[0][1]))
    out1 = Nx.add(Nx.multiply(a, matrix[1][0]), Nx.multiply(b, matrix[1][1]))

    [out0, out1] |> Nx.concatenate(axis: 1) |> Nx.reshape({1 <<< qubits})
  end

  defp apply_cnot(state, control, target, qubits) do
    size = 1 <<< qubits
    control_mask = 1 <<< control
    target_mask = 1 <<< target

    # CNOT is an involution, so the same index map serves as the gather indices.
    indices =
      for index <- 0..(size - 1) do
        if (index &&& control_mask) == 0, do: index, else: bxor(index, target_mask)
      end

    Nx.take(state, Nx.tensor(indices, type: {:s, 64}))
  end

  defp gate_matrix(:h, _params) do
    k = 1.0 / :math.sqrt(2.0)
    complex_matrix([[k, k], [k, -k]], [[0.0, 0.0], [0.0, 0.0]])
  end

  defp gate_matrix(:x, _params), do: complex_matrix([[0.0, 1.0], [1.0, 0.0]], zeros())
  defp gate_matrix(:y, _params), do: complex_matrix(zeros(), [[0.0, -1.0], [1.0, 0.0]])
  defp gate_matrix(:z, _params), do: complex_matrix([[1.0, 0.0], [0.0, -1.0]], zeros())

  defp gate_matrix(:rx, params) do
    {c, s} = half_angle(params)
    complex_matrix([[c, 0.0], [0.0, c]], [[0.0, -s], [-s, 0.0]])
  end

  defp gate_matrix(:ry, params) do
    {c, s} = half_angle(params)
    complex_matrix([[c, -s], [s, c]], zeros())
  end

  defp gate_matrix(:rz, params) do
    {c, s} = half_angle(params)
    complex_matrix([[c, 0.0], [0.0, c]], [[-s, 0.0], [0.0, s]])
  end

  defp pauli_matrix(:pauli_x), do: gate_matrix(:x, %{})
  defp pauli_matrix(:pauli_y), do: gate_matrix(:y, %{})
  defp pauli_matrix(:pauli_z), do: gate_matrix(:z, %{})

  defp half_angle(params) do
    theta = params |> Map.fetch!(:theta) |> to_float()
    {:math.cos(theta / 2), :math.sin(theta / 2)}
  end

  defp to_float(%Nx.Tensor{} = tensor), do: tensor |> Nx.as_type({:f, 64}) |> Nx.to_number()
  defp to_float(value) when is_number(value), do: value / 1

  defp zeros, do: [[0.0, 0.0], [0.0, 0.0]]

  defp complex_matrix(real, imag) do
    Nx.complex(
      Nx.tensor(real, type: {:f, 64}),
      Nx.tensor(imag, type: {:f, 64})
    )
  end
end
