# Actual CompiledEvolution.evolve/2 comparison including topology planning,
# coefficient preparation, bounded cache lookup, compilation, execution and
# synchronized result transfer. Baseline is the exact #58 merge ancestor.
# Reproduce from a checkout including that revision:
#   MIX_ENV=test NXQ_ENABLE_EXLA=1 mix run bench/h24_fusion_integrated.exs -- repeated 16 8 7 baseline-first
# To measure genuine repeated-rotation absolute error vs an independent f64
# smaller-system oracle (unused wires factored out):
#   MIX_ENV=test NXQ_ENABLE_EXLA=1 mix run bench/h24_fusion_integrated.exs -- drift
alias NxQuantum.Adapters.Simulators.StateVector
alias NxQuantum.Adapters.Simulators.StateVector.Cache
alias NxQuantum.Adapters.Simulators.StateVector.CompiledEvolution
alias NxQuantum.Adapters.Simulators.StateVector.CompiledProgramCache
alias NxQuantum.Adapters.Simulators.StateVector.Float64Path
alias NxQuantum.Adapters.Simulators.StateVector.State
alias NxQuantum.Circuit
alias NxQuantum.GateOperation

defmodule H24IntegratedFusionBench do
  @moduledoc false
  import Bitwise

  @baseline "3e368289d66618be89a6dc3b0f751cec6fd89a72"

  def setup do
    {:ok, _} = Application.ensure_all_started(:exla)
    _ = EXLA.Client.fetch!(:host)

    {source, 0} =
      System.cmd("git", ["show", @baseline <> ":lib/nx_quantum/adapters/simulators/state_vector/compiled_evolution.ex"])

    Code.compile_string(
      String.replace(
        source,
        "defmodule NxQuantum.Adapters.Simulators.StateVector.CompiledEvolution do",
        "defmodule H24ExactUnfusedBaseline do"
      )
    )
  end

  defp op(name, wires, params \\ []), do: GateOperation.new(name, wires, params)

  defp build(:repeated, width, reps, offset) do
    [a, b, c, d] = [0, 1, width - 2, width - 1]

    ops =
      Enum.flat_map(1..reps, fn i ->
        theta = 0.2 + :math.sin(i * 0.17) + offset

        [
          op(:h, [a]),
          op(:rx, [d], theta: theta),
          op(:cnot, [d, a]),
          op(:ry, [b], theta: theta / 2),
          op(:h, [c]),
          op(:cnot, [a, c]),
          op(:rx, [a], theta: -theta / 3),
          op(:y, [b]),
          op(:cnot, [b, d])
        ]
      end)

    circuit(width, ops)
  end

  defp build(:diagonal, width, reps, offset) do
    wires = [0, 1, width - 2, width - 1]

    ops =
      Enum.map(wires, &op(:h, [&1])) ++
        Enum.flat_map(1..reps, fn i ->
          Enum.flat_map(wires, fn wire -> [op(:rz, [wire], theta: 0.14 * i + offset), op(:z, [wire])] end)
        end)

    circuit(width, ops)
  end

  defp build(:shallow, width, _reps, offset) do
    circuit(width, [
      op(:h, [0]),
      op(:rx, [1], theta: 0.7 + offset),
      op(:cnot, [width - 1, width - 2]),
      op(:rz, [0], theta: 0.8 + offset)
    ])
  end

  defp circuit(width, operations), do: Enum.reduce(operations, Circuit.new(qubits: width), &Circuit.add_gate(&2, &1))

  defp synchronized(module, circuit) do
    result = apply(module, :evolve, [circuit, [compiler: EXLA, client: :host]])
    true = match?(%{__struct__: EXLA.Backend}, result.data)
    binary = Nx.to_binary(result)
    Nx.reshape(Nx.from_binary(binary, Nx.type(result)), Nx.shape(result))
  end

  defp reset do
    Cache.reset()
    CompiledProgramCache.reset()
  end

  defp cache_tag do
    plans =
      Enum.map(:ets.tab2list(:nxq_compiled_program_cache), fn
        {{:evolution, {:c, 64}, plan, _, _, _}, _, _} -> plan
        {{plan, _, _, _}, _, _} when is_list(plan) -> plan
      end)

    Enum.map(plans, fn
      {:fused, blocks} -> {:fused, Enum.frequencies(Enum.map(blocks, &{&1.kind, length(&1.wires), length(&1.steps)}))}
      plan when is_list(plan) -> :unfused
    end)
  end

  defp run_module(module, original, changed, samples) do
    reset()
    {cold, result} = :timer.tc(fn -> synchronized(module, original) end)
    warm = for _ <- 1..samples, do: elem(:timer.tc(fn -> synchronized(module, original) end), 0)
    changed_results = Enum.map(changed, fn next -> :timer.tc(fn -> synchronized(module, next) end) end)
    times = Enum.map(changed_results, &elem(&1, 0))
    results = Enum.map(changed_results, &elem(&1, 1))
    {%{cold_us: cold, warm_us: warm, changed_us: times, cache: cache_tag()}, result, results}
  end

  def run(scenario, width, reps, samples, order) do
    original = build(scenario, width, reps, 0.0)
    changed = Enum.map([0.197, -0.31, 0.43], &build(scenario, width, reps, &1))

    modules =
      if order == "baseline-first",
        do: [baseline: H24ExactUnfusedBaseline, candidate: CompiledEvolution],
        else: [candidate: CompiledEvolution, baseline: H24ExactUnfusedBaseline]

    results = Map.new(modules, fn {which, module} -> {which, run_module(module, original, changed, samples)} end)
    {base, base_state, base_changed} = results.baseline
    {candidate, candidate_state, candidate_changed} = results.candidate
    changed_max = base_changed |> Enum.zip(candidate_changed) |> Enum.map(fn {a, b} -> delta(a, b) end) |> Enum.max()

    IO.inspect(
      %{
        width: width,
        gates: length(original.operations),
        scenario: scenario,
        order: order,
        baseline: base,
        candidate: candidate,
        max_error: delta(base_state, candidate_state),
        changed_max_error: changed_max,
        baseline_norm_error: norm_error(base_state),
        candidate_norm_error: norm_error(candidate_state)
      },
      label: "integrated_fusion_benchmark",
      limit: :infinity
    )
  end

  defp delta(a, b), do: Nx.to_number(Nx.reduce_max(Nx.abs(Nx.subtract(a, b))))
  defp norm_error(state), do: abs(Nx.to_number(Nx.sum(Nx.pow(Nx.abs(Nx.as_type(state, :c128)), 2))) - 1.0)

  defp drift_circuit(:ry, width, control, target, theta) do
    ops = List.duplicate(op(:ry, [control], theta: theta), 64) ++ [op(:cnot, [control, target])]
    %{circuit(width, ops) | measurement: %{observable: :pauli_z, wire: target}}
  end

  defp drift_circuit(:rz, width, control, _target, theta) do
    ops = [op(:h, [control])] ++ List.duplicate(op(:rz, [control], theta: theta), 64)
    %{circuit(width, ops) | measurement: %{observable: :pauli_y, wire: control}}
  end

  defp embed_small(state, :ry, width) do
    Enum.reduce(0..3, Nx.broadcast(Nx.tensor(0, type: :c128), {1 <<< width}), fn i, acc ->
      mapped = (i &&& 1) ||| (i >>> 1) <<< (width - 1)
      Nx.put_slice(acc, [mapped], Nx.reshape(state[i], {1}))
    end)
  end

  defp embed_small(state, :rz, width) do
    Enum.reduce(0..1, Nx.broadcast(Nx.tensor(0, type: :c128), {1 <<< width}), fn i, acc ->
      Nx.put_slice(acc, [i <<< (width - 1)], Nx.reshape(state[i], {1}))
    end)
  end

  defp value(state, %{observable: :pauli_z, wire: wire}, width),
    do: state |> Nx.as_type(:c128) |> State.expectation_pauli_z(wire, width) |> Nx.to_number()

  defp value(state, %{observable: :pauli_y, wire: wire}, width),
    do: state |> Nx.as_type(:c128) |> State.expectation_pauli_y(wire, width) |> Nx.to_number()

  def drift do
    for {kind, theta, width, small_width, small_control} <- [
          {:ry, 0.005, 16, 2, 1},
          {:ry, 0.007, 16, 2, 1},
          {:rz, 0.013, 16, 1, 0},
          {:rz, 0.013, 18, 1, 0}
        ] do
      big = drift_circuit(kind, width, width - 1, 0, theta)
      small = drift_circuit(kind, small_width, small_control, 0, theta)
      expected_state = small |> Float64Path.evolve() |> embed_small(kind, width)

      expected_value =
        small |> Float64Path.expectation(small.measurement.observable, small.measurement.wire) |> Nx.to_number()

      reset()
      baseline = synchronized(H24ExactUnfusedBaseline, big)
      reset()
      candidate = synchronized(CompiledEvolution, big)

      {actual_value, facts} =
        StateVector.expectation_with_simulation(big, runtime_profile: :cpu_compiled, cache_evolved_state: false)

      IO.inspect(
        %{
          kind: kind,
          width: width,
          theta: theta,
          oracle_value: expected_value,
          baseline_state_abs_error_vs_f64: delta(baseline, expected_state),
          candidate_state_abs_error_vs_f64: delta(candidate, expected_state),
          state_delta_vs_baseline: delta(candidate, baseline),
          baseline_expectation_abs_error_vs_f64: abs(value(baseline, big.measurement, width) - expected_value),
          candidate_expectation_abs_error_vs_f64: abs(value(candidate, big.measurement, width) - expected_value),
          candidate_public_f32_value_error: abs(Nx.to_number(actual_value) - expected_value),
          baseline_norm_error: norm_error(baseline),
          candidate_norm_error: norm_error(candidate),
          facts: facts
        },
        label: "repeated_rotation_drift"
      )
    end
  end
end

H24IntegratedFusionBench.setup()

case Enum.reject(System.argv(), &(&1 == "--")) do
  [scenario, width, reps, samples, order]
  when scenario in ["repeated", "diagonal", "shallow"] and order in ["baseline-first", "candidate-first"] ->
    H24IntegratedFusionBench.run(
      String.to_existing_atom(scenario),
      String.to_integer(width),
      String.to_integer(reps),
      String.to_integer(samples),
      order
    )

  ["drift"] ->
    H24IntegratedFusionBench.drift()

  _ ->
    raise("usage: scenario width reps samples baseline-first|candidate-first; or drift")
end
