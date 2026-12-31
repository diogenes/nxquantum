defmodule NxQuantum.Estimator do
  @moduledoc """
  Execution facade for expectation and probability estimation.

  v0.2 scope:
  - deterministic runtime profile resolution,
  - expectation evaluation through application/service boundaries.
  """

  alias NxQuantum.Application.BatchExecutor
  alias NxQuantum.Application.ExecuteCircuit
  alias NxQuantum.Circuit
  alias NxQuantum.Estimator.Batch
  alias NxQuantum.Estimator.ExecutionMode
  alias NxQuantum.Estimator.ObservableSpecs
  alias NxQuantum.Estimator.Precision
  alias NxQuantum.Estimator.Result
  alias NxQuantum.Estimator.SampledExpval
  alias NxQuantum.Estimator.Scalar
  alias NxQuantum.OptionKeys

  @spec expectation(Circuit.t(), keyword()) :: Nx.Tensor.t()
  def expectation(%Circuit{} = circuit, opts \\ []) do
    case checked_expectation(circuit, opts, "NxQuantum.Estimator.expectation/2") do
      {:ok, tensor} ->
        tensor

      {:error, metadata} ->
        raise ArgumentError, "runtime profile resolution failed: #{inspect(metadata)}"
    end
  end

  @spec expectation_result(Circuit.t(), keyword()) :: {:ok, Nx.Tensor.t()} | {:error, map()}
  def expectation_result(%Circuit{} = circuit, opts \\ []) do
    checked_expectation(circuit, opts, "NxQuantum.Estimator.expectation_result/2")
  end

  @spec run(Circuit.t(), keyword()) :: {:ok, Result.t()} | {:error, map()}
  def run(%Circuit{} = circuit, opts \\ []) do
    unknown = OptionKeys.validate(opts, :estimator, "NxQuantum.Estimator.run/2")

    with {:ok, normalized_specs} <- ObservableSpecs.normalize(opts),
         {:ok, result} <- Batch.run(circuit, normalized_specs, opts) do
      {:ok, OptionKeys.put_unknown(result, unknown)}
    end
  end

  defp checked_expectation(circuit, opts, entrypoint) do
    _unknown = OptionKeys.validate(opts, :estimator, entrypoint)
    Scalar.run(circuit, opts)
  end

  @spec sampled_expectation_from_counts(map(), keyword()) :: {:ok, Nx.Tensor.t()} | {:error, map()}
  def sampled_expectation_from_counts(counts, opts \\ []) when is_map(counts) do
    SampledExpval.from_counts(counts, opts)
  end

  @spec batched_expectation((Nx.Tensor.t() -> Circuit.t()), Nx.Tensor.t(), keyword()) ::
          {:ok, Nx.Tensor.t()} | {:error, map()}
  def batched_expectation(circuit_builder, %Nx.Tensor{} = params_batch, opts \\ [])
      when is_function(circuit_builder, 1) do
    shape = Nx.shape(params_batch)

    with :ok <- validate_batch_shape(shape) do
      if vectorized_sweep?(opts, params_batch) do
        vectorized_batch(circuit_builder, params_batch, opts)
      else
        circuit_builder |> batch_results(params_batch, opts) |> assemble_batch(opts)
      end
    end
  end

  defp vectorized_sweep?(opts, params_batch) do
    count = elem(Nx.shape(params_batch), 0)

    count in 2..4096 and Keyword.get(opts, :batch_evolution) == :vectorized and f64_sweep?(opts) and
      !Keyword.get(opts, :parallel, false) and Keyword.get(opts, :shots) == nil and
      ExecuteCircuit.supports_vectorized_expectations?(opts)
  end

  defp vectorized_batch(circuit_builder, params_batch, opts) do
    prepared =
      Enum.map(Nx.to_flat_list(params_batch), fn value ->
        value |> parameter_tensor(params_batch, opts) |> circuit_builder.() |> Scalar.prepare(opts)
      end)

    case Enum.split_while(prepared, &match?({:ok, _}, &1)) do
      {_prefix, []} ->
        rows = Enum.map(prepared, fn {:ok, {circuit, simulator_opts, _opts}} -> {circuit, simulator_opts} end)

        case ExecuteCircuit.vectorized_expectations(rows) do
          :unsupported ->
            prepared |> execute_prepared() |> assemble_batch(opts)

          result ->
            result
        end

      {prefix, [error | _]} ->
        # A later preparation error must not hide an earlier computation fault.
        _ = execute_prepared(prefix)
        error
    end
  end

  defp execute_prepared(prepared) do
    Enum.map(prepared, fn {:ok, row} ->
      {:ok, value, _facts} = Scalar.run_prepared(row)
      {:ok, value}
    end)
  end

  defp assemble_batch(results, opts) do
    case Enum.find(results, &match?({:error, _}, &1)) do
      nil ->
        values =
          results
          |> Enum.map(fn {:ok, tensor} -> Nx.to_number(tensor) end)
          |> Nx.tensor(type: sweep_output_type(results, opts))

        {:ok, values}

      error ->
        error
    end
  end

  defp validate_batch_shape(shape) do
    if tuple_size(shape) == 1 do
      :ok
    else
      {:error, %{code: :invalid_batch_shape, expected: {:batch}, received: shape}}
    end
  end

  defp batch_results(circuit_builder, params_batch, opts) do
    values = Nx.to_flat_list(params_batch)

    # Scalar.run/2 rather than expectation_result/2, so an element does not log a warning
    # each time. batched_expectation/3 is not validated in phase 1 (KG-25 names run/2,
    # expectation_result/2 and Sampler.run/2 only).
    BatchExecutor.run(values, opts, fn value ->
      value
      |> parameter_tensor(params_batch, opts)
      |> circuit_builder.()
      |> Scalar.run(opts)
    end)
  end

  defp parameter_tensor(value, params_batch, opts) do
    if f64_sweep?(opts), do: Nx.tensor(value, type: Nx.type(params_batch)), else: Nx.tensor(value)
  end

  defp sweep_output_type(results, opts) do
    if f64_sweep?(opts) and Enum.all?(results, fn {:ok, value} -> Nx.type(value) == {:f, 64} end),
      do: {:f, 64},
      else: {:f, 32}
  end

  defp f64_sweep?(opts), do: ExecutionMode.deterministic?(opts) and Precision.output_type(opts) == {:f, 64}
end
