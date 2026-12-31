defmodule NxQuantum.Estimator.Scalar do
  @moduledoc false

  alias NxQuantum.Application.ExecuteCircuit
  alias NxQuantum.Circuit
  alias NxQuantum.Estimator.ExecutionMode
  alias NxQuantum.Estimator.Measurement
  alias NxQuantum.Estimator.Precision
  alias NxQuantum.Estimator.RuntimeProfile
  alias NxQuantum.Estimator.Stochastic
  alias NxQuantum.Ports.Simulator

  @spec run(Circuit.t(), keyword()) :: {:ok, Nx.Tensor.t()} | {:error, map()}
  def run(%Circuit{} = circuit, opts) do
    with {:ok, value, _facts} <- run_with_simulation(circuit, opts) do
      {:ok, value}
    end
  end

  @spec run_with_simulation(Circuit.t(), keyword()) ::
          {:ok, Nx.Tensor.t(), Simulator.simulation_facts()} | {:error, map()}
  def run_with_simulation(%Circuit{} = circuit, opts) do
    with {:ok, prepared} <- prepare(circuit, opts) do
      run_prepared(prepared)
    end
  end

  @spec prepare(Circuit.t(), keyword()) :: {:ok, {Circuit.t(), keyword(), keyword()}} | {:error, map()}
  def prepare(%Circuit{} = circuit, opts) do
    with {:ok, measured_circuit} <- Measurement.apply(circuit, opts),
         {:ok, selection} <- RuntimeProfile.resolve_with_context(opts, kind: :scalar, qubits: measured_circuit.qubits) do
      {:ok, {measured_circuit, [runtime_profile: selection.profile] ++ opts, opts}}
    end
  end

  @spec run_prepared({Circuit.t(), keyword(), keyword()}) ::
          {:ok, Nx.Tensor.t(), Simulator.simulation_facts()} | {:error, map()}
  def run_prepared({measured_circuit, simulator_opts, opts}) do
    {tensor, facts} = ExecuteCircuit.expectation_with_simulation(measured_circuit, simulator_opts)

    if ExecutionMode.stochastic?(opts) do
      estimated =
        tensor
        |> Nx.to_number()
        |> Stochastic.apply_noise(opts)
        |> Stochastic.maybe_sample(opts)

      {:ok, Nx.tensor(estimated, type: output_type(opts)), facts}
    else
      {:ok, Precision.cast_result(tensor, opts), facts}
    end
  end

  # Experimental precision: :f64 keeps float64 outputs; the default stays float32.
  defp output_type(opts) do
    if Keyword.get(opts, :precision) == :f64, do: {:f, 64}, else: {:f, 32}
  end
end
