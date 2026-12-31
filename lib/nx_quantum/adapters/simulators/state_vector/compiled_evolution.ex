defmodule NxQuantum.Adapters.Simulators.StateVector.CompiledEvolution do
  @moduledoc false

  import Bitwise
  import Nx.Defn

  alias NxQuantum.Adapters.Simulators.StateVector.CompiledProgramCache
  alias NxQuantum.Adapters.Simulators.StateVector.Float64Path
  alias NxQuantum.Adapters.Simulators.StateVector.Fusion
  alias NxQuantum.Adapters.Simulators.StateVector.MatrixLibrary
  alias NxQuantum.Circuit
  alias NxQuantum.GateOperation

  @spec evolve(Circuit.t(), keyword()) :: Nx.Tensor.t()
  def evolve(%Circuit{qubits: qubits, operations: operations}, opts) do
    {precision, opts} = Keyword.pop(opts, :precision, :f32)
    type = if precision == :f64, do: {:c, 128}, else: {:c, 64}
    size = 1 <<< qubits
    {plan, inputs} = operations |> Enum.map(&plan_operation(&1, qubits, precision)) |> Enum.unzip()
    plan = if precision == :f32, do: maybe_fuse(plan, operations, qubits, opts), else: plan
    inputs = List.to_tuple(inputs)
    zero = Nx.tensor(0)
    templates = Nx.to_template(inputs)
    key = {:evolution, type, plan, size, templates, opts}

    program =
      CompiledProgramCache.fetch(key, fn ->
        Nx.Defn.compile(
          &execute/3,
          [Nx.to_template(zero), templates, [plan: plan, size: size, type: type]],
          Keyword.put(opts, :cache, false)
        )
      end)

    program.(zero, inputs)
  end

  @doc false
  @spec f64_expectations(Nx.Tensor.t(), [map()], pos_integer(), keyword()) :: Nx.Tensor.t()
  def f64_expectations(state, specs, qubits, opts) do
    {scalar?, opts} = Keyword.pop(opts, :scalar?, false)
    template = Nx.to_template(state)
    specs = Enum.map(specs, fn %{observable: observable, wire: wire} -> %{observable: observable, wire: wire} end)
    static = [specs: specs, qubits: qubits, scalar?: scalar?]
    key = {:f64_expectations, template, static, opts}

    program =
      CompiledProgramCache.fetch(key, fn ->
        Nx.Defn.compile(&evaluate_f64/2, [template, static], Keyword.put(opts, :cache, false))
      end)

    program.(state)
  end

  defn evaluate_f64(state, opts \\ []) do
    opts = keyword!(opts, specs: [], qubits: 1, scalar?: false)
    evaluate_f64_specs(state, opts[:specs], opts[:qubits], opts[:scalar?])
  end

  deftransformp evaluate_f64_specs(state, specs, qubits, scalar?) do
    values =
      Enum.map(specs, fn %{observable: observable, wire: wire} ->
        Float64Path.expectation_from_state(state, observable, wire, qubits)
      end)

    if scalar?, do: hd(values), else: Nx.stack(values)
  end

  # Only the measured host EXLA c64 profile is opted in. Ineligible circuits
  # keep the original plan and executable key, including dynamic CNOT masks.
  defp maybe_fuse(plan, operations, qubits, opts) do
    if Keyword.get(opts, :compiler) == EXLA and Keyword.get(opts, :client) == :host do
      case Fusion.selected_plan(operations, qubits) do
        :unfused -> plan
        {:fused, _blocks} = selected -> selected
      end
    else
      plan
    end
  end

  defp plan_operation(%GateOperation{name: :cnot, wires: [control, target]}, _qubits, _precision) do
    {:cnot, {Nx.tensor(1 <<< control, type: :s64), Nx.tensor(1 <<< target, type: :s64)}}
  end

  defp plan_operation(%GateOperation{name: name, wires: [wire]} = operation, qubits, precision)
       when name in [:h, :x, :y, :z, :rx, :ry, :rz] do
    coefficients = coefficients(operation, precision)

    {{:single, MatrixLibrary.single_qubit_layout_plan(wire, qubits)}, coefficients}
  end

  defp plan_operation(%GateOperation{name: name}, _qubits, :f64),
    do: raise(ArgumentError, "precision: :f64 does not support gate #{inspect(name)} yet")

  defp plan_operation(%GateOperation{name: name}, _qubits, _precision),
    do: raise(ArgumentError, "compiled evolution does not support gate #{inspect(name)}")

  defp coefficients(operation, :f64), do: Float64Path.single_gate_coefficients(operation)

  defp coefficients(operation, :f32) do
    operation
    |> MatrixLibrary.single_qubit_gate_coefficients()
    |> Map.new(fn {key, value} -> {key, Nx.as_type(value, {:c, 64})} end)
  end

  defn execute(zero, inputs, opts \\ []) do
    opts = keyword!(opts, plan: [], size: 2, type: {:c, 64})
    initial = {opts[:size]} |> Nx.iota() |> Nx.equal(zero) |> Nx.as_type(opts[:type])
    apply_plan(initial, opts[:plan], inputs)
  end

  deftransformp apply_plan(state, {:fused, blocks}, inputs),
    do: Fusion.apply_plan(state, blocks, inputs)

  deftransformp apply_plan(state, plan, inputs) do
    Enum.reduce(Enum.zip(plan, Tuple.to_list(inputs)), state, fn
      {:cnot, {control_mask, target_mask}}, acc ->
        indices = Nx.iota(Nx.shape(acc), type: :s64)
        flipped = Nx.bitwise_xor(indices, target_mask)
        indices = Nx.select(Nx.not_equal(Nx.bitwise_and(indices, control_mask), 0), flipped, indices)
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
