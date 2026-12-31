# Compare the existing rank-2 feature-map kernel to explicit row vectorization.
alias NxQuantum.Kernels

for {rows, features} <- [{32, 16}, {128, 32}, {256, 16}] do
  x = {rows, features} |> Nx.iota(type: :f32) |> Nx.sin()
  base = fn -> Kernels.matrix(x, gamma: 0.7) end

  vectorized = fn ->
    scaled = x |> Nx.vectorize(:row) |> Nx.multiply(Nx.tensor(0.7)) |> Nx.add(Nx.tensor(0.0))
    mapped = [Nx.cos(scaled), Nx.sin(scaled)] |> Nx.concatenate(axis: 0) |> Nx.devectorize(keep_names: false)
    mapped |> Nx.dot([1], Nx.transpose(mapped), [0]) |> Nx.as_type(:f64)
  end

  delta = base.() |> Nx.subtract(vectorized.()) |> Nx.abs() |> Nx.reduce_max() |> Nx.to_number()
  samples = for _ <- 1..3, do: {base |> :timer.tc() |> elem(0), vectorized |> :timer.tc() |> elem(0)}
  IO.inspect(%{rows: rows, features: features, max_delta: delta, warm_us: samples})
end
