defmodule NxQuantum.Mitigation.Extrapolation do
  @moduledoc false

  # Shared zero-noise extrapolation math for the Richardson and polynomial
  # least-squares passes. Both estimate f(0) as a fixed linear combination of
  # the measured values, w . y, and propagate per-point standard errors through
  # the same weights: sigma = sqrt(sum_i w_i^2 sigma_i^2), assuming independent
  # per-point errors and an unweighted fit.

  alias NxQuantum.Estimator.Result, as: EstimatorResult
  alias NxQuantum.Mitigation.LeastSquares
  alias NxQuantum.Mitigation.Trace
  alias NxQuantum.Sampler.Result, as: SamplerResult

  @default_scales [1.0, 2.0, 3.0]
  @default_degree 1
  @minimum_points 2

  @spec apply(term(), keyword(), atom(), :richardson | :poly_ls) :: {:ok, term()} | {:error, map()}
  def apply(result, opts, pass, method) when is_struct(result, EstimatorResult) or is_struct(result, SamplerResult) do
    with {:ok, scales} <- validate_scales(opts),
         {:ok, values} <- validate_values(opts, scales),
         {:ok, std_errors} <- validate_std_errors(opts, scales),
         {:ok, degree} <- validate_degree(method, opts, scales),
         {:ok, weights} <- weights(method, scales, degree) do
      value = dot(weights, values)
      std_error = standard_error(weights, std_errors)

      entry = put_degree(%{pass: pass, scales: scales, extrapolated_value: value, std_error: std_error}, method, degree)

      {:ok, %{result | metadata: Trace.append(result.metadata, entry)}}
    end
  end

  def apply(_result, _opts, _pass, _method) do
    {:error, error(reason: :unsupported_result)}
  end

  defp validate_scales(opts) do
    scales = Keyword.get(opts, :scales, @default_scales)

    cond do
      not (is_list(scales) and Enum.all?(scales, &is_number/1)) ->
        {:error, error(reason: :invalid_scales, scales: scales)}

      length(scales) < @minimum_points ->
        {:error, error(reason: :too_few_points, scales: scales, minimum: @minimum_points)}

      true ->
        validate_float_scales(scales)
    end
  end

  defp validate_float_scales(scales) do
    xs = floats(scales)

    if length(Enum.uniq(xs)) != length(xs) or close_scales?(xs) do
      {:error, error(reason: :duplicate_scales, scales: scales)}
    else
      {:ok, scales}
    end
  rescue
    # Elixir permits arbitrary integers, but a scale must be representable
    # by the float64 abscissae used by the extrapolation algorithms.
    ArithmeticError -> {:error, error(reason: :invalid_scales, scales: scales)}
  end

  # Two scales closer than this are reported as duplicates: as abscissae merge,
  # the Lagrange weights and the Vandermonde Gram matrix blow up.
  @minimum_separation 1.0e-9

  defp close_scales?(scales) do
    scales
    |> Enum.sort()
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.any?(&too_close?/1)
  end

  # Opposite-sign scales already separated by the minimum cannot be
  # duplicates; avoid overflowing b - a for extreme finite floats.
  defp too_close?([a, b]) when a <= -@minimum_separation and b >= 0.0, do: false
  defp too_close?([a, b]) when a <= 0.0 and b >= @minimum_separation, do: false
  defp too_close?([a, b]), do: b - a < @minimum_separation

  defp validate_values(opts, scales) do
    case Keyword.get(opts, :values) do
      nil -> {:error, error(reason: :missing_values)}
      values -> validate_numbers(values, scales, :invalid_values)
    end
  end

  defp validate_std_errors(opts, scales) do
    case Keyword.get(opts, :std_errors) do
      nil ->
        {:ok, nil}

      std_errors ->
        if numbers_of_length?(std_errors, length(scales)) and Enum.all?(std_errors, &(&1 >= 0)) do
          {:ok, std_errors}
        else
          {:error, error(reason: :invalid_std_errors, expected_length: length(scales))}
        end
    end
  end

  defp validate_numbers(values, scales, reason) do
    if numbers_of_length?(values, length(scales)) do
      {:ok, values}
    else
      {:error, error(reason: reason, expected_length: length(scales))}
    end
  end

  defp numbers_of_length?(list, expected) when is_list(list) do
    length(list) == expected and Enum.all?(list, &is_number/1)
  end

  defp numbers_of_length?(_value, _expected), do: false

  defp validate_degree(:richardson, _opts, _scales), do: {:ok, nil}

  defp validate_degree(:poly_ls, opts, scales) do
    degree = Keyword.get(opts, :degree, @default_degree)
    points = length(scales)

    cond do
      not (is_integer(degree) and degree >= 0) ->
        {:error, error(reason: :invalid_degree, degree: degree)}

      degree >= points ->
        {:error, error(reason: :degree_too_large, degree: degree, points: points)}

      true ->
        {:ok, degree}
    end
  end

  defp weights(:richardson, scales, _degree), do: {:ok, richardson_weights(floats(scales))}
  defp weights(:poly_ls, scales, degree), do: poly_ls_weights(floats(scales), scales, degree)

  # Lagrange basis polynomials evaluated at 0: w_i = prod_{j != i} x_j / (x_j - x_i).
  defp richardson_weights(xs) do
    indexed = Enum.with_index(xs)

    for {xi, i} <- indexed do
      Enum.reduce(indexed, 1.0, fn
        {_xj, ^i}, acc -> acc
        {xj, _j}, acc -> acc * xj / (xj - xi)
      end)
    end
  end

  # Guard the estimated induced 1-norm condition number of G = V'V. This
  # is not the square of the induced 1-norm condition of V (the square
  # relation holds for the spectral norm, in exact full-rank arithmetic).
  # The finite threshold and analytic regression tolerance are empirical,
  # not universal forward error guarantees. See H2.7 risk R1 in the roadmap.
  @max_condition_number 1.0e8

  # Unweighted least-squares fit y ~ V c with the Vandermonde matrix V.
  # Preserve the Gram threshold, but compute the intercept weights with
  # a compact QR factorization rather than solving the normal equations.
  defp poly_ls_weights(xs, scales, degree) do
    rows = Enum.map(xs, fn x -> Enum.map(0..degree, &:math.pow(x, &1)) end)

    # This is small classical validation on host scalar lists, not quantum
    # state execution. Some native inverse solvers add their own absolute
    # determinant cutoff, which is not a Gram 1-norm condition test. Keep
    # the specified guard consistent across ambient simulation backends.
    condition =
      Nx.with_default_backend(Nx.BinaryBackend, fn ->
        vandermonde = Nx.tensor(rows, type: {:f, 64})
        gram = Nx.dot(Nx.transpose(vandermonde), vandermonde)
        condition_number(gram)
      end)

    with condition when is_number(condition) and condition <= @max_condition_number <- condition,
         {:ok, weights} <- LeastSquares.weights(rows) do
      {:ok, weights}
    else
      condition -> ill_conditioned(scales, degree, if(is_number(condition), do: condition, else: :infinity))
    end
  rescue
    # Finite scales may still overflow when forming V or the Gram condition
    # product. Refuse unrepresentable arithmetic rather than leaking a BEAM
    # ArithmeticError.
    ArithmeticError -> ill_conditioned(scales, degree, :infinity)
  end

  defp condition_number(gram) do
    with true <- finite_matrix?(gram),
         inverse = Nx.LinAlg.invert(gram),
         true <- finite_matrix?(inverse),
         g when is_number(g) <- norm_1(gram),
         i when is_number(i) <- norm_1(inverse) do
      g * i
    else
      _ -> :infinity
    end
  catch
    # Nx's normalized inverse solve may signal rank loss by this specific
    # ArgumentError instead of returning a NaN tensor even on BinaryBackend.
    # Other exceptions are not fit refusals.
    :error, %ArgumentError{message: "can't solve for singular matrix"} -> :infinity
  end

  defp finite_matrix?(matrix), do: matrix |> Nx.to_flat_list() |> Enum.all?(&is_number/1)

  defp ill_conditioned(scales, degree, condition) do
    {:error, error(reason: :ill_conditioned, scales: scales, degree: degree, condition_number: condition)}
  end

  # Induced 1-norm: the largest absolute column sum.
  defp norm_1(matrix) do
    matrix
    |> Nx.abs()
    |> Nx.sum(axes: [0])
    |> Nx.reduce_max()
    |> Nx.to_number()
  end

  defp standard_error(_weights, nil), do: nil

  defp standard_error(weights, std_errors) do
    variance = dot(Enum.map(weights, &(&1 * &1)), Enum.map(std_errors, &(&1 * &1)))
    :math.sqrt(variance)
  end

  defp put_degree(entry, :poly_ls, degree), do: Map.put(entry, :degree, degree)
  defp put_degree(entry, :richardson, _degree), do: entry

  defp dot(a, b) do
    a |> Enum.zip(b) |> Enum.reduce(0.0, fn {x, y}, acc -> acc + x * y end)
  end

  defp floats(values), do: Enum.map(values, &(&1 * 1.0))

  defp error(attrs) do
    attrs
    |> Map.new()
    |> Map.put(:code, :invalid_mitigation_input)
  end
end
