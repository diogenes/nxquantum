defmodule NxQuantum.Estimator.Batch.Strategies.Deterministic do
  @moduledoc false

  @behaviour NxQuantum.Estimator.Batch.Strategy

  alias NxQuantum.Application.ExecuteCircuit
  alias NxQuantum.Circuit
  alias NxQuantum.Estimator.ResultBuilder
  alias NxQuantum.Estimator.RuntimeProfile
  alias NxQuantum.Estimator.StrategyObservability

  @impl true
  @spec run(Circuit.t(), [map()], keyword()) :: {:ok, NxQuantum.Estimator.Result.t()} | {:error, map()}
  def run(circuit, [], opts) do
    with {:ok, selection} <-
           RuntimeProfile.resolve_with_context(
             opts,
             kind: :batch,
             qubits: circuit.qubits,
             observable_specs: []
           ) do
      result_opts = RuntimeProfile.apply_selection_metadata(opts, selection)
      result_opts = StrategyObservability.apply(result_opts, selection, [], executed?: false)
      {:ok, ResultBuilder.build(Nx.tensor([], type: output_type(opts)), [], result_opts)}
    end
  end

  def run(circuit, observable_specs, opts) do
    measured_circuit = %{circuit | measurement: hd(observable_specs)}

    with {:ok, selection} <-
           RuntimeProfile.resolve_with_context(
             opts,
             kind: :batch,
             qubits: circuit.qubits,
             observable_specs: observable_specs
           ) do
      result_opts = RuntimeProfile.apply_selection_metadata(opts, selection)

      {values, facts} =
        ExecuteCircuit.expectations_with_simulation(
          measured_circuit,
          observable_specs,
          [runtime_profile: selection.profile] ++ simulator_options(result_opts)
        )

      values =
        if output_type(opts) == {:f, 64} and Nx.type(values) == {:f, 64}, do: values, else: Nx.as_type(values, {:f, 32})

      result_opts = StrategyObservability.apply(result_opts, selection, observable_specs, simulation: facts)
      {:ok, ResultBuilder.build(values, observable_specs, result_opts)}
    end
  end

  # Explicit top-level f64 is authoritative for the deterministic state-vector path.
  # Do not alter the existing nested option semantics for default f32 callers.
  defp simulator_options(opts) do
    if output_type(opts) == {:f, 64} do
      Keyword.update(opts, :backend_opts, [], &Keyword.delete(&1, :precision))
    else
      opts
    end
  end

  defp output_type(opts) do
    if Keyword.get(opts, :precision) == :f64, do: {:f, 64}, else: {:f, 32}
  end
end
