defmodule NxQuantum.Adapters.Simulators.StateVector.CompiledEvolution do
  @moduledoc false

  import Bitwise
  import Nx.Defn

  alias NxQuantum.Adapters.Simulators.StateVector.CompiledProgramCache
  alias NxQuantum.Adapters.Simulators.StateVector.MatrixLibrary
  alias NxQuantum.Circuit
  alias NxQuantum.GateOperation

  @spec evolve(Circuit.t(), keyword()) :: Nx.Tensor.t()
  def evolve(%Circuit{qubits: qubits, operations: operations}, opts) do
    size = 1 <<< qubits
    {plan, inputs} = operations |> Enum.map(&plan_operation(&1, qubits)) |> Enum.unzip()
    inputs = List.to_tuple(inputs)
    zero = Nx.tensor(0)
    templates = Nx.to_template(inputs)
    key = {plan, size, templates, opts}

    program =
      CompiledProgramCache.fetch(key, fn ->
        Nx.Defn.compile(
          &execute/3,
          [Nx.to_template(zero), templates, [plan: plan, size: size]],
          Keyword.put(opts, :cache, false)
        )
      end)

    program.(zero, inputs)
  end

  defp plan_operation(%GateOperation{name: :cnot, wires: [control, target]}, qubits) do
    {:permutation, MatrixLibrary.cnot_permutation(control, target, qubits)}
  end

  defp plan_operation(%GateOperation{name: name, wires: [wire]} = operation, qubits)
       when name in [:h, :x, :y, :z, :rx, :ry, :rz] do
    {{:single, MatrixLibrary.single_qubit_layout_plan(wire, qubits)},
     MatrixLibrary.single_qubit_gate_coefficients(operation)}
  end

  defp plan_operation(%GateOperation{name: name}, _qubits),
    do: raise(ArgumentError, "compiled evolution does not support gate #{inspect(name)}")

  defn execute(zero, inputs, opts \\ []) do
    opts = keyword!(opts, plan: [], size: 2)
    initial = {opts[:size]} |> Nx.iota() |> Nx.equal(zero) |> Nx.as_type({:c, 64})
    apply_plan(initial, opts[:plan], inputs)
  end

  deftransformp apply_plan(state, plan, inputs) do
    Enum.reduce(Enum.zip(plan, Tuple.to_list(inputs)), state, fn
      {:permutation, indices}, acc ->
        Nx.take(acc, indices)

      {{:single, layout}, %{g00: g00, g01: g01, g10: g10, g11: g11}}, acc ->
        shaped = Nx.reshape(acc, layout.pair_shape)
        a = Nx.slice_along_axis(shaped, 0, 1, axis: 1)
        b = Nx.slice_along_axis(shaped, 1, 1, axis: 1)
        out0 = Nx.add(Nx.multiply(g00, a), Nx.multiply(g01, b))
        out1 = Nx.add(Nx.multiply(g10, a), Nx.multiply(g11, b))
        [out0, out1] |> Nx.concatenate(axis: 1) |> Nx.reshape(layout.state_shape)
    end)
  end
end
