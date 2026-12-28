defmodule NxQuantum.Research.RepeatedBlock do
  @moduledoc false
  import Nx.Defn

  alias Nx.Defn.Evaluator
  alias NxQuantum.Adapters.Simulators.StateVector.MatrixLibrary
  alias NxQuantum.GateOperation

  def plan(operations, qubits) do
    Enum.map(operations, fn
      %GateOperation{name: :cnot, wires: [control, target]} ->
        {:permutation, MatrixLibrary.cnot_permutation(control, target, qubits)}

      %GateOperation{name: name, wires: [wire]} = operation when name in [:h, :x, :y, :z, :rx, :ry, :rz] ->
        {:single, MatrixLibrary.single_qubit_layout_plan(wire, qubits),
         MatrixLibrary.single_qubit_gate_coefficients(operation)}

      op ->
        raise ArgumentError, "unsupported research gate: #{inspect(op)}"
    end)
  end

  def run(state, plan, repetitions, opts \\ []) do
    if !(is_integer(repetitions) and repetitions >= 0), do: raise(ArgumentError, "invalid repetitions")
    compiler = Keyword.get(opts, :compiler, Evaluator)
    Nx.Defn.jit(&repeat/3, compiler: compiler).(state, Nx.tensor(repetitions, type: :s64), plan: plan)
  end

  # Same numerical operations, expanded at trace time, for a matched compiler comparison.
  def run_expanded(state, plan, repetitions, opts \\ []) do
    if !(is_integer(repetitions) and repetitions >= 0), do: raise(ArgumentError, "invalid repetitions")
    compiler = Keyword.get(opts, :compiler, Evaluator)
    expanded = plan |> List.duplicate(repetitions) |> List.flatten()
    Nx.Defn.jit(&expanded/2, compiler: compiler).(state, plan: expanded)
  end

  defn expanded(state, opts \\ []) do
    opts = keyword!(opts, plan: [])
    apply_block(state, opts[:plan])
  end

  defn repeat(state, repetitions, opts \\ []) do
    opts = keyword!(opts, plan: [])

    {state, _, _} =
      while {state, i = 0, repetitions}, i < repetitions do
        {apply_block(state, opts[:plan]), i + 1, repetitions}
      end

    state
  end

  deftransformp apply_block(state, plan) do
    Enum.reduce(plan, state, fn
      {:permutation, indices}, acc ->
        Nx.take(acc, indices)

      {:single, layout, %{g00: g00, g01: g01, g10: g10, g11: g11}}, acc ->
        reshaped = Nx.reshape(acc, layout.pair_shape)
        v0 = Nx.slice_along_axis(reshaped, 0, 1, axis: 1)
        v1 = Nx.slice_along_axis(reshaped, 1, 1, axis: 1)
        out0 = Nx.add(Nx.multiply(g00, v0), Nx.multiply(g01, v1))
        out1 = Nx.add(Nx.multiply(g10, v0), Nx.multiply(g11, v1))
        [out0, out1] |> Nx.concatenate(axis: 1) |> Nx.reshape(layout.state_shape)
    end)
  end
end
