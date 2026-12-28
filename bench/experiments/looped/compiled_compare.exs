alias NxQuantum.Adapters.Simulators.StateVector.State
alias NxQuantum.GateOperation, as: Gate
alias NxQuantum.Research.RepeatedBlock

Code.require_file("repeated_block.exs", __DIR__)

if !Code.ensure_loaded?(EXLA), do: raise("EXLA not available")

time = fn f ->
  :timer.tc(fn -> Nx.to_binary(f.()) end)
end

med = fn f ->
  for_result = for(_ <- 1..5, do: elem(time.(f), 0))
  for_result |> Enum.sort() |> Enum.at(2)
end

IO.puts(
  "nx=#{Application.spec(:nx, :vsn)} exla=#{Application.spec(:exla, :vsn)} cpu same compiled gate kernels; first call and warm medians us"
)

for n <- [2, 6], r <- [1, 10, 100] do
  ops = [Gate.new(:ry, [0], theta: 0.19), Gate.new(:cnot, [0, 1]), Gate.new(:rz, [1], theta: 0.31)]
  plan = RepeatedBlock.plan(ops, n)
  psi = State.initial_state(n)
  a = fn -> RepeatedBlock.run_expanded(psi, plan, r, compiler: EXLA) end
  b = fn -> RepeatedBlock.run(psi, plan, r, compiler: EXLA) end
  {first_a, _} = time.(a)
  {first_b, _} = time.(b)
  error = a.() |> Nx.subtract(b.()) |> Nx.abs() |> Nx.reduce_max() |> Nx.to_number()
  if error > 2.0e-6, do: raise("compiled mismatch: #{error}")

  IO.puts(
    "n=#{n},r=#{r},expanded_first_us=#{first_a},loop_first_us=#{first_b},expanded_warm_us=#{med.(a)},loop_warm_us=#{med.(b)},max_error=#{error}"
  )
end
