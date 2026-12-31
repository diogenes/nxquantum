defmodule NxQuantum.Grad.Adjoint do
  @moduledoc false

  import Bitwise

  alias NxQuantum.Circuit
  alias NxQuantum.GateOperation
  alias NxQuantum.Grad.Error

  @supported_gates [:h, :x, :y, :z, :rx, :ry, :rz, :cnot]
  @parameterized_gates [:rx, :ry, :rz]

  @spec value_and_grad((Nx.Tensor.t() -> Nx.Tensor.t()), Nx.Tensor.t(), keyword()) ::
          {Nx.Tensor.t(), Nx.Tensor.t()}
  def value_and_grad(fun, %Nx.Tensor{} = params, opts) do
    circuit_builder = Keyword.get(opts, :circuit_builder)

    if !is_function(circuit_builder, 1) do
      raise Error.new(:adjoint_requires_circuit_builder)
    end

    circuit =
      case circuit_builder.(params) do
        %Circuit{} = c -> c
        invalid -> raise Error.new(:adjoint_invalid_circuit_builder, %{value: inspect(invalid)})
      end

    ensure_measurement!(circuit)
    ensure_supported_operations!(circuit.operations)
    precision = precision!(opts, params, circuit.operations)

    adjoint_value_and_grad(fun, params, circuit, precision)
  end

  defp adjoint_value_and_grad(fun, params, %Circuit{} = circuit, precision) do
    value = fun.(params)
    qubits = circuit.qubits
    ops = circuit.operations
    param_count = Nx.size(params)
    op_to_param = op_to_param_index_map(ops, param_count)
    type = real_type(precision)

    # Only the current forward state is retained. During the reverse sweep its
    # predecessor is recovered with the inverse unitary, not a stored history.
    psi =
      Enum.reduce(ops, initial_state(qubits, type), fn op, state ->
        apply_step(state, gate_step(op, qubits, type))
      end)

    lambda = apply_step(psi, observable_step(circuit, qubits, type))

    {grad_values, _psi, _lambda} =
      ops
      |> Enum.with_index()
      |> Enum.reverse()
      |> Enum.reduce({%{}, psi, lambda}, fn {op, op_index}, {acc_grads, psi_j, lambda_j} ->
        updated_grads =
          case Map.fetch(op_to_param, op_index) do
            {:ok, param_index} ->
              contribution = gradient_contribution(op, psi_j, lambda_j, qubits, type)
              Map.update(acc_grads, param_index, contribution, &(&1 + contribution))

            :error ->
              acc_grads
          end

        inverse = op |> gate_step(qubits, type) |> inverse_step()
        {updated_grads, apply_step(psi_j, inverse), apply_step(lambda_j, inverse)}
      end)

    grads = Enum.map(0..(param_count - 1)//1, &Map.get(grad_values, &1, 0.0))

    {value, to_tensor(grads, Nx.shape(params))}
  end

  # For RX/RY/RZ, dU/dθ = (-i/2) P U. With ψ_j = U ψ_{j-1}, the
  # gradient is Im <λ_j|P|ψ_j>. Compute it before inverting either state.
  defp gradient_contribution(%GateOperation{name: name, wires: [wire]}, psi, lambda, qubits, type) do
    generator = generator(name)

    projected = apply_step(psi, single_step(generator, wire, qubits, type))

    lambda
    |> Nx.conjugate()
    |> Nx.multiply(projected)
    |> Nx.sum()
    |> Nx.imag()
    |> Nx.to_number()
  end

  defp precision!(opts, params, ops) do
    case Keyword.fetch(opts, :precision) do
      {:ok, :f32} -> :f32
      {:ok, :f64} -> :f64
      {:ok, unsupported} -> raise Error.new(:unsupported_precision, %{precision: unsupported})
      :error -> inferred_precision(params, ops)
    end
  end

  # Preserve implicit promotion when a caller already supplied f64 tensors.
  defp inferred_precision(params, ops) do
    if Nx.type(params) == {:f, 64} or Enum.any?(ops, &f64_rotation?/1), do: :f64, else: :f32
  end

  defp f64_rotation?(%GateOperation{params: %{theta: %Nx.Tensor{} = theta}}), do: Nx.type(theta) == {:f, 64}
  defp f64_rotation?(_op), do: false

  defp op_to_param_index_map(ops, param_count) do
    param_op_positions =
      ops
      |> Enum.with_index()
      |> Enum.filter(fn {%GateOperation{name: name}, _i} -> name in @parameterized_gates end)
      |> Enum.map(fn {_op, i} -> i end)

    if length(param_op_positions) != param_count do
      raise Error.new(:adjoint_parameter_mismatch, %{
              parameter_count: param_count,
              parameterized_gate_count: length(param_op_positions)
            })
    end

    param_op_positions
    |> Enum.with_index()
    |> Map.new(fn {op_index, param_index} -> {op_index, param_index} end)
  end

  defp ensure_measurement!(%Circuit{measurement: nil}) do
    raise Error.new(:adjoint_requires_measurement)
  end

  defp ensure_measurement!(%Circuit{}), do: :ok

  defp ensure_supported_operations!(operations) do
    Enum.each(operations, fn %GateOperation{name: name} ->
      if name not in @supported_gates do
        raise Error.new(:unsupported_gradient_mode, %{operation: name, mode: :adjoint})
      end
    end)
  end

  defp observable_step(%Circuit{measurement: %{observable: :pauli_x, wire: wire}}, qubits, type),
    do: single_step(:x, wire, qubits, type)

  defp observable_step(%Circuit{measurement: %{observable: :pauli_y, wire: wire}}, qubits, type),
    do: single_step(:y, wire, qubits, type)

  defp observable_step(%Circuit{measurement: %{observable: :pauli_z, wire: wire}}, qubits, type),
    do: single_step(:z, wire, qubits, type)

  defp observable_step(%Circuit{measurement: %{observable: observable}}, _qubits, _type) do
    raise Error.new(:unsupported_observable, %{observable: observable, mode: :adjoint})
  end

  defp gate_step(%GateOperation{name: :cnot, wires: [control, target]}, qubits, _type) do
    indices = Nx.iota({1 <<< qubits}, type: {:s, 64})
    control_set = Nx.not_equal(Nx.bitwise_and(indices, 1 <<< control), 0)
    flipped = Nx.bitwise_xor(indices, 1 <<< target)
    {:permutation, Nx.select(control_set, flipped, indices)}
  end

  defp gate_step(%GateOperation{name: name, wires: [wire], params: params}, qubits, type)
       when name in @parameterized_gates do
    matrix = rotation(name, Map.fetch!(params, :theta), type)
    {:single, pair_shape(wire, qubits), matrix}
  end

  defp gate_step(%GateOperation{name: name, wires: [wire]}, qubits, type), do: single_step(name, wire, qubits, type)

  defp single_step(name, wire, qubits, type), do: {:single, pair_shape(wire, qubits), local_matrix(name, type)}

  defp inverse_step({:permutation, _indices} = step), do: step

  defp inverse_step({:single, shape, matrix}), do: {:single, shape, Nx.conjugate(Nx.transpose(matrix))}

  defp apply_step(state, {:permutation, indices}), do: Nx.take(state, indices)

  # The middle axis is the target bit: wire 0 is the least significant bit.
  # Contract just that axis against a 2x2 matrix, never an embedded 2^n x 2^n.
  defp apply_step(state, {:single, shape, matrix}) do
    state
    |> Nx.reshape(shape)
    |> then(&Nx.dot(matrix, [1], &1, [1]))
    |> Nx.transpose(axes: [1, 0, 2])
    |> Nx.reshape(Nx.shape(state))
  end

  defp pair_shape(wire, qubits), do: {1 <<< (qubits - wire - 1), 2, 1 <<< wire}

  defp initial_state(qubits, type) do
    {1 <<< qubits}
    |> Nx.iota(type: {:s, 64})
    |> Nx.equal(0)
    |> Nx.as_type(complex_type(type))
  end

  defp local_matrix(:h, type) do
    norm = 1.0 / :math.sqrt(2.0)
    Nx.tensor([[norm, norm], [norm, -norm]], type: complex_type(type))
  end

  defp local_matrix(:x, type), do: Nx.tensor([[0.0, 1.0], [1.0, 0.0]], type: complex_type(type))
  defp local_matrix(:z, type), do: Nx.tensor([[1.0, 0.0], [0.0, -1.0]], type: complex_type(type))

  defp local_matrix(:y, type) do
    Nx.complex(
      Nx.tensor([[0.0, 0.0], [0.0, 0.0]], type: type),
      Nx.tensor([[0.0, -1.0], [1.0, 0.0]], type: type)
    )
  end

  defp rotation(name, theta, type) do
    half = Nx.divide(scalar_tensor(theta, type), Nx.tensor(2.0, type: type))
    c = Nx.cos(half)
    s = Nx.sin(half)
    zero = Nx.tensor(0.0, type: type)

    generator = generator(name)

    # U = cos(θ/2) I - i sin(θ/2) P.
    Nx.add(
      Nx.multiply(c, Nx.eye(2, type: complex_type(type))),
      Nx.multiply(Nx.complex(zero, Nx.negate(s)), local_matrix(generator, type))
    )
  end

  defp generator(:rx), do: :x
  defp generator(:ry), do: :y
  defp generator(:rz), do: :z

  defp scalar_tensor(%Nx.Tensor{} = theta, type), do: Nx.as_type(theta, type)
  defp scalar_tensor(theta, type) when is_number(theta), do: Nx.tensor(theta, type: type)

  defp real_type(:f32), do: {:f, 32}
  defp real_type(:f64), do: {:f, 64}
  defp complex_type({:f, bits}), do: {:c, 2 * bits}

  defp to_tensor(values, shape) do
    values
    |> Nx.tensor(type: {:f, 64})
    |> Nx.reshape(shape)
  end
end
