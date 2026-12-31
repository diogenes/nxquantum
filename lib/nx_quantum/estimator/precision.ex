defmodule NxQuantum.Estimator.Precision do
  @moduledoc false

  @spec output_type(keyword()) :: Nx.Type.t()
  def output_type(opts) do
    precision = Keyword.get(Keyword.get(opts, :backend_opts, []), :precision, Keyword.get(opts, :precision))
    if precision == :f64, do: {:f, 64}, else: {:f, 32}
  end

  @spec cast_result(Nx.Tensor.t(), keyword()) :: Nx.Tensor.t()
  def cast_result(%Nx.Tensor{} = value, opts) do
    if output_type(opts) == {:f, 64} and Nx.type(value) == {:f, 64},
      do: value,
      else: Nx.as_type(value, {:f, 32})
  end
end
