# Reproduce from repo root (MIX_ENV=test):
#   NXQ_ENABLE_EXLA=1 mix run bench/h24_fusion.exs -- exla f32 12 10 5 4 repeated
# Use eval without EXLA and f64 to measure actual c128. Each run times a
# separate compiled executable for unfused and fused topology with the same
# input shapes/data. Host coefficient generation is excluded equally;
# Nx.to_binary synchronizes execution before the timer ends.
Code.require_file("test/support/fusion_fixtures.ex")

defmodule H24FusionBench do
  @moduledoc false
  import Nx.Defn

  alias NxQuantum.Adapters.Simulators.StateVector.Fusion
  alias NxQuantum.GateOperation
  alias NxQuantum.TestSupport.FusionFixtures, as: Fixtures

  defn execute(state, inputs, opts \\ []) do
    opts = keyword!(opts, plan: [])
    Fusion.apply_plan(state, opts[:plan], inputs)
  end

  defp op(name, wires, params \\ []), do: GateOperation.new(name, wires, params)

  defp operations(:repeated, active, reps, offset) do
    [a, b, c, d] = active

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
  end

  # A uniform 8-gate repeat supports independently varying active-wire count.
  defp operations(:dense_uniform, active, reps, offset) do
    count = length(active)

    Enum.map(0..(8 * reps - 1), fn i ->
      wire = Enum.at(active, rem(i, count))
      target = Enum.at(active, rem(i + 1, count))
      theta = 0.2 + :math.sin(i * 0.17) + offset

      case rem(i, 4) do
        0 when count > 1 -> op(:cnot, [wire, target])
        0 -> op(:h, [wire])
        1 -> op(:rx, [wire], theta: theta)
        2 -> op(:ry, [wire], theta: theta / 3)
        3 -> op(:y, [wire])
      end
    end)
  end

  defp operations(:diagonal, active, reps, offset) do
    Enum.map(active, &op(:h, [&1])) ++
      Enum.flat_map(1..reps, fn i ->
        Enum.flat_map(active, fn wire -> [op(:rz, [wire], theta: 0.14 * i + offset), op(:z, [wire])] end)
      end)
  end

  defp operations(:mixed, active, reps, offset) do
    [a, b, c, d] = active

    Enum.flat_map(1..reps, fn i ->
      theta = 0.2 + :math.cos(i * 0.17) + offset

      [
        op(:rx, [a], theta: theta),
        op(:cnot, [d, a]),
        op(:rz, [b], theta: theta),
        op(:h, [c]),
        op(:cnot, [b, d]),
        op(:z, [c])
      ]
    end)
  end

  defp operations(:shallow, active, _reps, offset) do
    [a, b, c, d] = active
    [op(:h, [a]), op(:rx, [b], theta: 0.7 + offset), op(:cnot, [d, c]), op(:rz, [a], theta: 0.8 + offset)]
  end

  defp compile(state, inputs, plan, compiler_opts) do
    {compile_us, run} =
      :timer.tc(fn ->
        Nx.Defn.compile(&execute/3, [Nx.to_template(state), Nx.to_template(inputs), [plan: plan]], compiler_opts)
      end)

    {first_us, result} = :timer.tc(fn -> synchronized(run, state, inputs) end)
    {run, %{compile_us: compile_us, first_execution_us: first_us}, result}
  end

  defp synchronized(run, state, inputs) do
    result = run.(state, inputs)
    binary = Nx.to_binary(result)
    Nx.reshape(Nx.from_binary(binary, Nx.type(result)), Nx.shape(result))
  end

  defp samples(run, state, inputs, count) do
    for _ <- 1..count do
      {us, _} = :timer.tc(fn -> synchronized(run, state, inputs) end)
      us
    end
  end

  defp delta(a, b), do: Nx.to_number(Nx.reduce_max(Nx.abs(Nx.subtract(a, b))))

  def run(compiler, type, qubits, reps, count, cap, scenario, active_count \\ 4) do
    active =
      case active_count do
        1 -> [qubits - 1]
        2 -> [0, qubits - 1]
        3 -> [0, div(qubits, 2), qubits - 1]
        4 -> [0, 1, qubits - 2, qubits - 1]
      end

    ops = operations(scenario, active, reps, 0.0)
    changed = operations(scenario, active, reps, 0.197)
    state = Fixtures.initial(qubits, type)
    inputs = Fixtures.inputs(ops, type)
    other_inputs = Fixtures.inputs(changed, type)
    fused = Fusion.plan(ops, qubits, cap)
    direct = Fusion.unfused_plan(ops, qubits)
    true = fused == Fusion.plan(changed, qubits, cap)

    compiler_opts =
      if compiler == :exla, do: [compiler: EXLA, client: :host, cache: false], else: [compiler: Nx.Defn.Evaluator]

    {direct_run, direct_cold, direct_result} = compile(state, inputs, direct, compiler_opts)
    {fused_run, fused_cold, fused_result} = compile(state, inputs, fused, compiler_opts)
    # Alternate order to reduce scheduler drift effects.
    {direct_warm, fused_warm} =
      1..count
      |> Enum.map_reduce([], fn i, acc ->
        if rem(i, 2) == 0 do
          [f] = samples(fused_run, state, inputs, 1)
          [d] = samples(direct_run, state, inputs, 1)
          {{d, f}, acc}
        else
          [d] = samples(direct_run, state, inputs, 1)
          [f] = samples(fused_run, state, inputs, 1)
          {{d, f}, acc}
        end
      end)
      |> elem(0)
      |> Enum.unzip()

    {changed_direct_us, changed_direct} = :timer.tc(fn -> synchronized(direct_run, state, other_inputs) end)
    {changed_fused_us, changed_fused} = :timer.tc(fn -> synchronized(fused_run, state, other_inputs) end)

    IO.inspect(
      %{
        compiler: compiler,
        precision: type,
        width: qubits,
        scenario: scenario,
        cap: cap,
        active_wires: active_count,
        gates: length(ops),
        fused_blocks: length(fused),
        block_shapes: Enum.frequencies(Enum.map(fused, &{&1.kind, length(&1.wires), length(&1.steps)})),
        direct_cold: direct_cold,
        fused_cold: fused_cold,
        direct_warm_us: direct_warm,
        fused_warm_us: fused_warm,
        changed_direct_us: changed_direct_us,
        changed_fused_us: changed_fused_us,
        state_max_error: delta(direct_result, fused_result),
        changed_max_error: delta(changed_direct, changed_fused),
        direct_norm_error: abs(Nx.to_number(Nx.sum(Nx.pow(Nx.abs(direct_result), 2))) - 1.0),
        fused_norm_error: abs(Nx.to_number(Nx.sum(Nx.pow(Nx.abs(fused_result), 2))) - 1.0)
      },
      label: "fusion_benchmark",
      limit: :infinity
    )
  end
end

args = Enum.reject(System.argv(), &(&1 == "--"))
args = if length(args) == 7, do: args ++ ["4"], else: args

case args do
  [compiler, precision, width, reps, count, cap, scenario, active]
  when compiler in ["eval", "exla"] and precision in ["f32", "f64"] and
         scenario in ["repeated", "diagonal", "mixed", "shallow", "dense_uniform"] ->
    q = String.to_integer(width)
    n = String.to_integer(reps)
    samples = String.to_integer(count)
    active_count = String.to_integer(active)
    if q < 4 or n < 1 or samples < 1 or active_count not in 1..4, do: raise("invalid workload")

    if active_count != 4 and scenario in ["repeated", "mixed", "shallow"],
      do: raise("scenario requires four active wires")

    type = if precision == "f64", do: {:c, 128}, else: {:c, 64}
    if compiler == "exla", do: Application.ensure_all_started(:exla)

    H24FusionBench.run(
      String.to_existing_atom(compiler),
      type,
      q,
      n,
      samples,
      String.to_integer(cap),
      String.to_existing_atom(scenario),
      active_count
    )

  [] ->
    H24FusionBench.run(:eval, {:c, 64}, 10, 4, 3, 4, :repeated)

  _ ->
    raise("usage: compiler precision width reps warm_samples cap scenario [active_wire_count]")
end
