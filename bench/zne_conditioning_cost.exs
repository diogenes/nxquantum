# Internal host CPU cost comparison, no timing assertion in CI. Baseline is
# the pre-#39 main implementation (public pass delegate), identical fixtures.
alias NxQuantum.Circuit
alias NxQuantum.Estimator
alias NxQuantum.Mitigation.Extrapolation

base = "f0fa5089c62da479c84761daf7c07d5d6240a8f4"
path = "lib/nx_quantum/mitigation/extrapolation.ex"
{source, 0} = System.cmd("git", ["show", "#{base}:#{path}"])

source
|> String.replace(
  "defmodule NxQuantum.Mitigation.Extrapolation do",
  "defmodule NxQuantum.Mitigation.BenchBaselineExtrapolation do"
)
|> Code.compile_string()

baseline = Module.concat(NxQuantum.Mitigation, BenchBaselineExtrapolation)
{:ok, estimate} = Estimator.run(Circuit.new(qubits: 1), observables: [:pauli_z], wire: 0)

median = fn samples -> samples |> Enum.sort() |> Enum.at(div(length(samples), 2)) end

run = fn module, opts ->
  {us, {:ok, result}} =
    :timer.tc(fn -> apply(module, :apply, [estimate, opts, :zne_poly_ls, :poly_ls]) end)

  {us, List.last(result.metadata.mitigation_trace).extrapolated_value}
end

IO.puts(
  "points,degree,baseline_first_us,candidate_first_us,baseline_warm_median_us,candidate_warm_median_us,max_value_delta"
)

for n <- [64, 256, 1024, 4096], degree <- [1, 2] do
  scales = Enum.map(0..(n - 1), &(1.0 + 2.0 * &1 / (n - 1)))
  values = Enum.map(scales, &(0.25 - 0.05 * &1))
  opts = [scales: scales, values: values, degree: degree]
  {b_first, _} = run.(baseline, opts)
  {c_first, _} = run.(Extrapolation, opts)

  samples =
    for i <- 0..8 do
      if rem(i, 2) == 0 do
        {b_us, b_value} = run.(baseline, opts)
        {c_us, c_value} = run.(Extrapolation, opts)
        {b_us, c_us, abs(b_value - c_value)}
      else
        {c_us, c_value} = run.(Extrapolation, opts)
        {b_us, b_value} = run.(baseline, opts)
        {b_us, c_us, abs(b_value - c_value)}
      end
    end

  b_warm = samples |> Enum.map(&elem(&1, 0)) |> median.()
  c_warm = samples |> Enum.map(&elem(&1, 1)) |> median.()
  delta = samples |> Enum.map(&elem(&1, 2)) |> Enum.max()
  IO.puts(Enum.join([n, degree, b_first, c_first, b_warm, c_warm, delta], ","))
end
