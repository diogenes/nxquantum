defmodule NxQuantum.TestSupport.FusionFixtures do
  @moduledoc false
  import Bitwise

  alias NxQuantum.GateOperation

  def initial(qubits, type) do
    {1 <<< qubits}
    |> Nx.iota(type: :s64)
    |> Nx.equal(0)
    |> Nx.as_type(type)
  end

  # Independent textbook coefficients with host double-precision trigonometry;
  # cast once to the requested dtype, never promote a rounded f32 result to f64.
  def inputs(operations, type) do
    operations
    |> Enum.map(fn
      %GateOperation{name: :cnot} -> {}
      %GateOperation{name: name, params: params} -> coefficients(name, params, type)
    end)
    |> List.to_tuple()
  end

  defp coefficients(name, params, type) do
    values = entries(name, params)

    [:g00, :g01, :g10, :g11]
    |> Enum.zip(Enum.map(values, &Nx.tensor(&1, type: type)))
    |> Map.new()
  end

  defp entries(:h, _) do
    k = 1.0 / :math.sqrt(2)
    [k, k, k, -k]
  end

  defp entries(:x, _), do: [0.0, 1.0, 1.0, 0.0]
  defp entries(:y, _), do: [0.0, Complex.new(0, -1), Complex.new(0, 1), 0.0]
  defp entries(:z, _), do: [1.0, 0.0, 0.0, -1.0]

  defp entries(:rx, params) do
    {c, s} = angle(params)
    [c, Complex.new(0, -s), Complex.new(0, -s), c]
  end

  defp entries(:ry, params) do
    {c, s} = angle(params)
    [c, -s, s, c]
  end

  defp entries(:rz, params) do
    {c, s} = angle(params)
    [Complex.new(c, -s), 0.0, 0.0, Complex.new(c, s)]
  end

  defp angle(%{theta: theta}) do
    value = if is_struct(theta, Nx.Tensor), do: Nx.to_number(theta), else: theta
    {:math.cos(value / 2), :math.sin(value / 2)}
  end
end
