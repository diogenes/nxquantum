# Internal, environment-specific comparison. No raw result snapshots are committed.
alias NxQuantum.Circuit
alias NxQuantum.Estimator
alias NxQuantum.Gates

backend =
  if System.get_env("NXQ_BENCH_EXLA") == "1" do
    {:ok, _} = Application.ensure_all_started(:exla)
    {EXLA.Backend, client: :host}
  else
    Nx.BinaryBackend
  end

Nx.with_default_backend(backend, fn ->
  for {qubits, count} <- [{4, 8}, {4, 32}, {8, 8}, {8, 32}] do
    params = Nx.tensor(Enum.map(1..count, &(&1 * 0.0123456789012345)), type: :f64)

    builder = fn theta ->
      theta = Nx.to_number(theta)

      Enum.reduce(0..(qubits - 1), Circuit.new(qubits: qubits), fn wire, circuit ->
        circuit
        |> Gates.h(wire)
        |> Gates.ry(wire, theta: theta + 0.01 * wire)
        |> Gates.cnot(control: wire, target: rem(wire + 1, qubits))
      end)
    end

    run = fn mode ->
      {:ok, values} = Estimator.batched_expectation(builder, params, precision: :f64, batch_evolution: mode)
      {:f, 64} = Nx.type(values)
      Nx.to_flat_list(values)
    end

    {scalar_first_us, scalar_values} = :timer.tc(fn -> run.(:scalar) end)
    {vector_first_us, vector_values} = :timer.tc(fn -> run.(:vectorized) end)
    delta = scalar_values |> Enum.zip(vector_values) |> Enum.map(fn {a, b} -> abs(a - b) end) |> Enum.max()

    samples =
      for _ <- 1..3 do
        {scalar_us, _} = :timer.tc(fn -> run.(:scalar) end)
        {vector_us, _} = :timer.tc(fn -> run.(:vectorized) end)
        {scalar_us, vector_us}
      end

    IO.inspect(%{
      qubits: qubits,
      batch: count,
      main_state_bytes: count * Integer.pow(2, qubits) * 16,
      max_delta: delta,
      first_us: {scalar_first_us, vector_first_us},
      warm_us: samples
    })
  end
end)
