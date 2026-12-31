defmodule NxQuantum.Adapters.Simulators.StateVector.Fusion do
  @moduledoc false

  import Bitwise
  import Nx.Defn

  alias NxQuantum.GateOperation

  @single_gates [:h, :x, :y, :z, :rx, :ry, :rz]
  @diagonal_gates [:z, :rz]
  @max_block_wires 4

  @spec plan([GateOperation.t()], pos_integer(), pos_integer()) :: [map()]
  def plan(operations, qubits, max_wires \\ @max_block_wires) do
    validate_dimensions!(qubits, max_wires)

    {finished, pending} =
      operations
      |> Enum.with_index()
      |> Enum.reduce({[], nil}, fn {op, index}, {finished, pending} ->
        group = describe!(op, index, qubits)
        extend_or_flush(group, pending, finished, qubits, max_wires)
      end)

    case pending do
      nil -> Enum.reverse(finished)
      group -> Enum.reverse([finish(group, qubits) | finished])
    end
  end

  @spec unfused_plan([GateOperation.t()], pos_integer()) :: [map()]
  def unfused_plan(operations, qubits) do
    validate_dimensions!(qubits, @max_block_wires)

    operations
    |> Enum.with_index()
    |> Enum.map(fn {op, index} -> op |> describe!(index, qubits) |> finish(qubits) end)
  end

  defp validate_dimensions!(qubits, max_wires) do
    if !(is_integer(qubits) and qubits >= 1 and is_integer(max_wires) and
           max_wires in 2..@max_block_wires) do
      raise ArgumentError,
            "fusion requires positive qubits and a local block cap in 2..#{@max_block_wires}"
    end
  end

  defp describe!(%GateOperation{name: name, wires: [wire]}, index, qubits) when name in @single_gates do
    validate_wires!([wire], qubits)
    kind = if name in @diagonal_gates, do: :diagonal, else: :dense
    %{kind: kind, wires: [wire], reversed_steps: [{:single, wire, index}]}
  end

  defp describe!(%GateOperation{name: :cnot, wires: [control, target]}, index, qubits) do
    validate_wires!([control, target], qubits)

    if control == target, do: raise(ArgumentError, "fusion CNOT requires distinct wires")

    %{kind: :dense, wires: Enum.sort([control, target]), reversed_steps: [{:cnot, control, target, index}]}
  end

  defp describe!(%GateOperation{name: name}, _index, _qubits),
    do: raise(ArgumentError, "fusion does not support gate #{inspect(name)}")

  defp validate_wires!(wires, qubits) do
    if !Enum.all?(wires, &(is_integer(&1) and &1 >= 0 and &1 < qubits)) do
      raise ArgumentError, "fusion wire outside circuit: #{inspect(wires)} for #{qubits} qubits"
    end
  end

  defp extend_or_flush(group, nil, finished, _qubits, _max_wires), do: {finished, group}

  defp extend_or_flush(group, pending, finished, qubits, max_wires) do
    union = Enum.sort(Enum.uniq(pending.wires ++ group.wires))

    if pending.kind == group.kind and length(union) <= max_wires do
      {finished, %{pending | wires: union, reversed_steps: group.reversed_steps ++ pending.reversed_steps}}
    else
      {[finish(pending, qubits) | finished], group}
    end
  end

  defp finish(group, qubits) do
    local = group.wires |> Enum.with_index() |> Map.new()

    steps =
      group.reversed_steps
      |> Enum.reverse()
      |> Enum.map(fn
        {:single, wire, index} ->
          {:single, Map.fetch!(local, wire), index}

        {:cnot, control, target, index} ->
          {:cnot, Map.fetch!(local, control), Map.fetch!(local, target), index}
      end)

    # Wire 0 is LSB. The leftmost tensor axis is the MSB; selected wires
    # become consecutive leading axes in descending physical wire order.
    selected_axes = Enum.map(Enum.reverse(group.wires), &(qubits - 1 - &1))
    axes = selected_axes ++ Enum.reject(0..(qubits - 1), &(&1 in selected_axes))
    inverse_axes = Enum.map(0..(qubits - 1), fn axis -> Enum.find_index(axes, &(&1 == axis)) end)

    %{
      kind: group.kind,
      wires: group.wires,
      steps: steps,
      qubits: qubits,
      axes: axes,
      inverse_axes: inverse_axes,
      bit_shape: List.to_tuple(List.duplicate(2, qubits))
    }
  end

  # Static topology descriptors and dynamic input coefficients. This transform
  # stages the local composition and state application in the calling Defn
  # program. No concrete gate values enter the descriptor or a cache.
  deftransform apply_plan(state, plan, inputs) do
    Enum.reduce(plan, state, fn block, acc -> apply_block(acc, block, inputs) end)
  end

  # Singletons use the same pairwise (or gather) path as the unfused executor.
  defp apply_block(state, %{steps: [{:single, _local, index}], wires: [wire], qubits: qubits}, inputs) do
    apply_single(state, elem(inputs, index), wire, qubits)
  end

  defp apply_block(state, %{steps: [{:cnot, control, target, _index}], wires: wires, qubits: qubits}, _inputs) do
    apply_cnot(state, Enum.at(wires, control), Enum.at(wires, target), qubits)
  end

  defp apply_block(state, %{kind: :dense} = block, inputs) do
    local_qubits = length(block.wires)
    dim = 1 <<< local_qubits
    identity = Nx.eye(dim, type: Nx.type(state))

    # Apply each gate to the local identity's rows. Columns enumerate basis
    # inputs, so the ordered reduction yields U_last ... U_first.
    matrix =
      Enum.reduce(block.steps, identity, fn
        {:single, wire, index}, acc -> apply_single(acc, elem(inputs, index), wire, local_qubits)
        {:cnot, control, target, _index}, acc -> apply_cnot(acc, control, target, local_qubits)
      end)

    state
    |> flatten_block(block)
    |> then(&Nx.dot(matrix, &1))
    |> restore_block(state, block)
  end

  defp apply_block(state, %{kind: :diagonal} = block, inputs) do
    local_qubits = length(block.wires)
    dim = 1 <<< local_qubits

    diagonal =
      Enum.reduce(block.steps, Nx.broadcast(Nx.tensor(1, type: Nx.type(state)), {dim}), fn {:single, wire, index}, acc ->
        apply_diagonal(acc, elem(inputs, index), wire, local_qubits)
      end)

    state
    |> flatten_block(block)
    |> Nx.multiply(Nx.reshape(diagonal, {dim, 1}))
    |> restore_block(state, block)
  end

  defp flatten_block(state, block) do
    dim = 1 <<< length(block.wires)
    trailing = 1 <<< (block.qubits - length(block.wires))

    state
    |> Nx.reshape(block.bit_shape)
    |> Nx.transpose(axes: block.axes)
    |> Nx.reshape({dim, trailing})
  end

  defp restore_block(updated, state, block) do
    updated
    |> Nx.reshape(block.bit_shape)
    |> Nx.transpose(axes: block.inverse_axes)
    |> Nx.reshape(Nx.shape(state))
  end

  # Works on both a single state column and the tiny local matrix's rows.
  defp apply_single(tensor, %{g00: g00, g01: g01, g10: g10, g11: g11}, wire, qubits) do
    {a, b} = pair_slices(tensor, wire, qubits)
    out0 = Nx.add(Nx.multiply(g00, a), Nx.multiply(g01, b))
    out1 = Nx.add(Nx.multiply(g10, a), Nx.multiply(g11, b))
    join_pair(out0, out1, tensor)
  end

  defp apply_diagonal(tensor, %{g00: g00, g11: g11}, wire, qubits) do
    {a, b} = pair_slices(tensor, wire, qubits)
    join_pair(Nx.multiply(g00, a), Nx.multiply(g11, b), tensor)
  end

  defp pair_slices(tensor, wire, qubits) do
    outer = 1 <<< (qubits - wire - 1)
    inner = 1 <<< wire
    columns = div(Nx.size(tensor), 1 <<< qubits)
    shaped = Nx.reshape(tensor, {outer, 2, inner, columns})
    {Nx.slice_along_axis(shaped, 0, 1, axis: 1), Nx.slice_along_axis(shaped, 1, 1, axis: 1)}
  end

  defp join_pair(a, b, original), do: [a, b] |> Nx.concatenate(axis: 1) |> Nx.reshape(Nx.shape(original))

  defp apply_cnot(tensor, control, target, qubits) do
    indices = Nx.iota({1 <<< qubits}, type: :s64)
    flipped = Nx.bitwise_xor(indices, 1 <<< target)
    selected = Nx.select(Nx.not_equal(Nx.bitwise_and(indices, 1 <<< control), 0), flipped, indices)
    Nx.take(tensor, selected, axis: 0)
  end
end
