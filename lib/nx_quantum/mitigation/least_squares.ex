defmodule NxQuantum.Mitigation.LeastSquares do
  @moduledoc false

  # V = Q₁R. The intercept is e₀ᵀR⁻¹Q₁ᵀy, so its linear weights are
  # Q₁R⁻ᵀe₀. The caller guards the Gram condition first. Compact Householder
  # reflectors avoid both solving the normal equations and allocating a full
  # points-by-points Q (including on the portable Nx backend).
  #
  # For n points and p columns, the algorithm uses O(n p + p²) working
  # storage and O(n p²) arithmetic, not a claim about peak BEAM RSS.
  @spec weights([[float()]]) :: {:ok, [float()]} | :rank_deficient
  def weights(rows) do
    columns = rows |> Enum.zip() |> Enum.map(&Tuple.to_list/1)

    with {:ok, upper, reversed_reflectors} <- triangularize(columns, 0, [], []) do
      z = forward_solve(upper)
      padded = z ++ List.duplicate(0.0, length(rows) - length(z))

      # Q = H₀ H₁ ... Hₚ₋₁, hence apply Hₚ₋₁ first.
      {:ok, Enum.reduce(reversed_reflectors, padded, &apply_reflector/2)}
    end
  end

  defp triangularize([], _k, reversed_upper, reversed_reflectors) do
    {:ok, Enum.reverse(reversed_upper), reversed_reflectors}
  end

  defp triangularize([column | rest], k, upper, reflectors) do
    {prefix, suffix} = Enum.split(column, k)

    with {:ok, diagonal, u} <- reflector(suffix) do
      householder = {k, u}
      trailing = Enum.map(rest, &apply_reflector(householder, &1))
      triangularize(trailing, k + 1, [prefix ++ [diagonal] | upper], [householder | reflectors])
    end
  end

  defp reflector(suffix) do
    largest = Enum.reduce(suffix, 0.0, &max(abs(&1), &2))

    if largest == 0.0 do
      :rank_deficient
    else
      # Scale the active column before taking its norm. Choosing alpha
      # opposite the leading sign avoids cancellation even for tiny tails.
      scaled = Enum.map(suffix, &(&1 / largest))
      norm = :math.sqrt(dot(scaled, scaled))
      alpha = if hd(scaled) >= 0.0, do: -norm, else: norm
      v = [hd(scaled) - alpha | tl(scaled)]
      v_norm = :math.sqrt(dot(v, v))
      {:ok, alpha * largest, Enum.map(v, &(&1 / v_norm))}
    end
  end

  defp apply_reflector({k, u}, column) do
    {prefix, suffix} = Enum.split(column, k)
    scale = 2.0 * dot(u, suffix)
    prefix ++ Enum.zip_with(suffix, u, &(&1 - scale * &2))
  end

  # Upper triangular R is stored by truncated columns. Solve Rᵀ z = e₀
  # with forward substitution, then reverse the accumulated solution.
  defp forward_solve(columns) do
    columns
    |> Enum.with_index()
    |> Enum.reduce([], fn {column, i}, solved ->
      prior = column |> Enum.take(i) |> Enum.reverse()
      rhs = if i == 0, do: 1.0, else: 0.0
      [(rhs - dot(prior, solved)) / List.last(column) | solved]
    end)
    |> Enum.reverse()
  end

  defp dot(a, b), do: a |> Enum.zip_with(b, &Kernel.*/2) |> Enum.reduce(0.0, &Kernel.+/2)
end
