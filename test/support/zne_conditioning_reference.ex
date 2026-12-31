defmodule NxQuantum.TestSupport.ZneConditioningReference do
  @moduledoc false
  import Bitwise

  # Exact arithmetic on the binary64 inputs, not their printed decimal values.
  def exact(xs, degree, datasets) do
    columns = for k <- 0..degree, do: Enum.map(xs, &power(ratio(&1), k))
    gram = for a <- columns, do: Enum.map(columns, &rational_dot(a, &1))
    inverse = invert(gram)
    condition = mul(norm_1(gram), norm_1(inverse))
    weights = columns |> transpose() |> Enum.map(&rational_dot(&1, hd(inverse)))
    intercepts = Enum.map(datasets, &rational_dot(weights, Enum.map(&1, fn x -> ratio(x) end)))

    %{
      condition_ratio: condition,
      condition: as_float(condition),
      intercept_ratios: intercepts,
      intercepts: Enum.map(intercepts, &as_float/1)
    }
  end

  def within?({n, d}, threshold), do: n <= d * threshold

  def error(value, expected_ratio) when is_number(value) do
    value |> ratio() |> sub(expected_ratio) |> absolute() |> as_float()
  end

  # Independent double precision Householder QR on V, not on V'V.
  # Sign choice avoids subtractive cancellation in the reflector.
  def qr(xs, degree, ys) do
    columns = for k <- 0..degree, do: Enum.map(xs, &:math.pow(&1, k))

    case triangularize(columns ++ [ys], degree) do
      {:ok, transformed} ->
        {r, [qty]} = Enum.split(transformed, degree + 1)
        {:ok, r |> back_substitute(qty, degree) |> hd()}

      :rank_deficient ->
        {:error, :rank_deficient}
    end
  end

  defp triangularize(columns, degree) do
    Enum.reduce_while(0..degree, {:ok, columns}, fn k, {:ok, cols} ->
      x = cols |> Enum.at(k) |> Enum.drop(k)
      norm = :math.sqrt(dot(x, x))

      if norm == 0.0 do
        {:halt, :rank_deficient}
      else
        alpha = if hd(x) >= 0.0, do: -norm, else: norm
        reflector = [hd(x) - alpha | tl(x)]
        squared = dot(reflector, reflector)

        if squared == 0.0 do
          {:halt, :rank_deficient}
        else
          {previous, [diagonal | trailing]} = Enum.split(cols, k)
          diagonal = Enum.take(diagonal, k) ++ [alpha | List.duplicate(0.0, length(x) - 1)]
          updated = Enum.map(trailing, &reflect(&1, reflector, 2.0 / squared, k))
          {:cont, {:ok, previous ++ [diagonal | updated]}}
        end
      end
    end)
  end

  defp reflect(column, reflector, beta, k) do
    {prefix, suffix} = Enum.split(column, k)
    factor = beta * dot(reflector, suffix)
    prefix ++ Enum.zip_with(suffix, reflector, &(&1 - factor * &2))
  end

  defp back_substitute(columns, qty, degree) do
    Enum.reduce(degree..0//-1, [], fn i, solved ->
      row = Enum.map(columns, &Enum.at(&1, i))
      tail = Enum.drop(row, i + 1)
      value = (Enum.at(qty, i) - dot(tail, solved)) / Enum.at(row, i)
      [value | solved]
    end)
  end

  defp dot(a, b), do: a |> Enum.zip_with(b, &Kernel.*/2) |> Enum.sum()

  # Gauss-Jordan exact inverse with a nonzero pivot. This is not the floating
  # path being assessed, and no Nx helpers are called.
  defp invert(matrix) do
    n = length(matrix)
    identity = for i <- 0..(n - 1), do: for(j <- 0..(n - 1), do: {if(i == j, do: 1, else: 0), 1})
    augmented = Enum.zip_with(matrix, identity, &Kernel.++/2)

    0..(n - 1)
    |> Enum.reduce(augmented, &eliminate/2)
    |> Enum.map(&Enum.drop(&1, n))
  end

  defp eliminate(k, rows) do
    pivot_offset = rows |> Enum.drop(k) |> Enum.find_index(&(Enum.at(&1, k) != {0, 1}))
    pivot_index = k + pivot_offset
    pivot = Enum.at(rows, pivot_index)
    rows = rows |> List.replace_at(pivot_index, Enum.at(rows, k)) |> List.replace_at(k, pivot)
    normalized = Enum.map(pivot, &divide(&1, Enum.at(pivot, k)))

    rows
    |> Enum.with_index()
    |> Enum.map(fn
      {_row, ^k} ->
        normalized

      {row, _index} ->
        factor = Enum.at(row, k)
        Enum.zip_with(row, normalized, &sub(&1, mul(factor, &2)))
    end)
  end

  defp norm_1(matrix) do
    matrix
    |> transpose()
    |> Enum.map(fn column -> Enum.reduce(column, {0, 1}, &add(absolute(&1), &2)) end)
    |> Enum.reduce({0, 1}, fn {n, d} = a, {m, e} = b -> if n * e > m * d, do: a, else: b end)
  end

  defp transpose(rows), do: rows |> Enum.zip() |> Enum.map(&Tuple.to_list/1)

  defp rational_dot(a, b), do: a |> Enum.zip_with(b, &mul/2) |> Enum.reduce({0, 1}, &add/2)
  defp ratio(x), do: Float.ratio(x * 1.0)
  defp power(_a, 0), do: {1, 1}
  defp power({n, d}, k), do: {Integer.pow(n, k), Integer.pow(d, k)}
  defp add({n, d}, {m, e}), do: reduce(n * e + m * d, d * e)
  defp sub({n, d}, {m, e}), do: reduce(n * e - m * d, d * e)
  defp mul({n, d}, {m, e}), do: reduce(n * m, d * e)
  defp divide({n, d}, {m, e}), do: reduce(n * e, d * m)
  defp absolute({n, d}), do: {abs(n), d}
  defp reduce(0, d) when d != 0, do: {0, 1}
  defp reduce(n, d) when d < 0, do: reduce(-n, -d)

  defp reduce(n, d) when d > 0 do
    gcd = Integer.gcd(abs(n), d)
    {div(n, gcd), div(d, gcd)}
  end

  # Do not convert arbitrary-size numerator/denominator directly to doubles:
  # either could overflow even when their ratio is modest. Rounded only for
  # reporting; threshold decisions and absolute errors use exact ratios.
  defp as_float({0, _d}), do: 0.0

  defp as_float({n, d}) do
    {numerator, ns} = scaled_integer(abs(n))
    {denominator, ds} = scaled_integer(d)
    sign = if n < 0, do: -1.0, else: 1.0
    sign * numerator / denominator * :math.pow(2.0, ns - ds)
  end

  defp scaled_integer(n) do
    shift = max(byte_size(Integer.to_string(n, 2)) - 55, 0)
    {n >>> shift, shift}
  end
end
