defmodule NxQuantum.TestSupport.ZneConditioningStudy do
  @moduledoc false

  alias NxQuantum.Circuit
  alias NxQuantum.Estimator
  alias NxQuantum.Mitigation
  alias NxQuantum.TestSupport.ZneConditioningReference, as: Reference

  @threshold 100_000_000
  @analytic_intercept 0.25

  # The grid spans scale separation, scale magnitude, negative/zero scales,
  # degree, and exact interpolation versus overdetermined fits. Finite small
  # matrices keep the exact rational oracle cheap enough for normal CI.
  def fixtures do
    for degree <- 0..5,
        points <- Enum.uniq([max(2, degree + 1), degree + 3]),
        {family, parameter, scales} <- scale_sets(points, degree) do
      %{
        id: "#{family}-#{parameter}-d#{degree}-n#{points}",
        family: family,
        degree: degree,
        scales: scales
      }
    end
  end

  defp scale_sets(n, 0) do
    [
      {:constant, 1, series(n, 1.0, 1.0)},
      {:constant, 2, series(n, -10.0, 20.0)},
      {:constant, 3, series(n, 1.0, 1.0e-8)}
    ]
  end

  defp scale_sets(n, _degree) do
    cluster =
      for step <- [
            1.0,
            0.1,
            0.03,
            0.01,
            0.003,
            0.001,
            0.0005,
            0.0003,
            0.00025,
            0.0002,
            0.00015,
            0.0001,
            0.00003,
            0.000001,
            0.00000001
          ] do
        {:cluster, step, series(n, 1.0, step)}
      end

    wide = for step <- [2.0, 5.0, 10.0, 20.0, 50.0, 100.0, 1000.0], do: {:wide, step, series(n, 1.0, step)}
    shifted = for start <- [0.0, 5.0, 10.0, 20.0, 100.0], do: {:shift, start, series(n, start, 1.0)}
    signed = for step <- [0.125, 1.0, 5.0], do: {:signed, step, series(n, -step * (n - 1) / 2, step)}
    irregular = [{:irregular, 1, for(i <- 0..(n - 1), do: i * i * 0.375 - 0.5)}]
    cluster ++ wide ++ shifted ++ signed ++ irregular
  end

  defp series(n, start, step), do: for(i <- 0..(n - 1), do: start + i * step)

  defp analytic_values(scales, degree) do
    largest = Enum.reduce(scales, 1.0, &max(abs(&1), &2))
    coefficients = [@analytic_intercept | for(k <- 1..degree//1, do: :math.pow(-1.0, k) / :math.pow(2.0, k + 2))]
    reversed = Enum.reverse(coefficients)
    Enum.map(scales, fn scale -> Enum.reduce(reversed, 0.0, &(&1 + &2 * (scale / largest))) end)
  end

  defp off_model_values(scales) do
    scales |> Enum.with_index() |> Enum.map(fn {_x, i} -> Enum.at([0.7, -0.4, 0.3, -0.2, 0.5, -0.1, 0.6, -0.3], i) end)
  end

  def native_fixtures do
    ids = [
      # All ten accepted cases whose old off-model arithmetic error exceeded
      # the existing 1e-8 regression tolerance.
      "cluster-0.003-d1-n2",
      "cluster-0.001-d1-n2",
      "cluster-0.0005-d1-n2",
      "cluster-0.001-d1-n4",
      "cluster-0.0005-d1-n4",
      "cluster-0.0003-d1-n4",
      "cluster-2.5e-4-d1-n4",
      "cluster-0.0002-d1-n4",
      "cluster-0.03-d2-n5",
      "cluster-0.1-d3-n6",
      # Constant, signed high degree, nearest accepted/rejected and severe
      # rank-loss rejection exercise the pipeline with a native result and
      # process default, while the classical condition guard stays portable.
      "constant-1-d0-n2",
      "signed-1.0-d5-n8",
      "shift-100.0-d1-n4",
      "wide-50.0-d2-n3",
      "cluster-1.0e-8-d5-n6"
    ]

    Enum.filter(fixtures(), &(&1.id in ids))
  end

  def measure(selected \\ fixtures(), opts \\ []) do
    estimate =
      Keyword.get_lazy(opts, :estimate, fn ->
        {:ok, result} = Estimator.run(Circuit.new(qubits: 1), observables: [:pauli_z], wire: 0)
        result
      end)

    Enum.map(selected, &measure_one(&1, estimate, opts))
  end

  defp measure_one(fixture, estimate, opts) do
    %{scales: xs, degree: degree} = fixture
    analytic = analytic_values(xs, degree)
    off_model = off_model_values(xs)
    exact = Reference.exact(xs, degree, [analytic, off_model])
    [a_ratio, o_ratio] = exact.intercept_ratios
    [a_exact, o_exact] = exact.intercepts
    a_public = public_fit(estimate, xs, degree, analytic)
    o_public = public_fit(estimate, xs, degree, off_model)
    a_qr = Reference.qr(xs, degree, analytic)
    o_qr = Reference.qr(xs, degree, off_model)

    {a_ungated, o_ungated} =
      if Keyword.get(opts, :ungated, true),
        do: unguarded(xs, degree, analytic, off_model),
        else: {:unavailable, :unavailable}

    Map.merge(fixture, %{
      points: length(xs),
      condition: exact.condition,
      expected_accepted: Reference.within?(exact.condition_ratio, @threshold),
      accepted: match?({:ok, _}, a_public),
      off_model_accepted: match?({:ok, _}, o_public),
      reason: failure_reason(a_public),
      off_model_reason: failure_reason(o_public),
      estimated_rejected_condition: rejected_condition(a_public),
      analytic_exact: a_exact,
      analytic_input_rounding: Reference.error(@analytic_intercept, a_ratio),
      analytic_qr_error: exact_error(a_qr, a_ratio),
      analytic_public_error: exact_error(a_public, a_ratio),
      analytic_intercept_error: intercept_error(a_public),
      analytic_ungated_error: exact_error(a_ungated, a_ratio),
      off_model_exact: o_exact,
      off_model_qr_error: exact_error(o_qr, o_ratio),
      off_model_public_error: exact_error(o_public, o_ratio),
      off_model_ungated_error: exact_error(o_ungated, o_ratio)
    })
  end

  defp public_fit(estimate, xs, degree, ys) do
    case Mitigation.pipeline(estimate, [{:zne_poly_ls, scales: xs, values: ys, degree: degree}]) do
      {:ok, output} -> {:ok, List.last(output.metadata.mitigation_trace).extrapolated_value}
      {:error, error} -> {:error, error}
    end
  end

  defp failure_reason({:ok, _}), do: nil
  defp failure_reason({:error, error}), do: error.reason
  defp rejected_condition({:ok, _}), do: nil
  defp rejected_condition({:error, error}), do: Map.get(error, :condition_number)
  defp exact_error({:ok, value}, expected), do: Reference.error(value, expected)
  defp exact_error(_result, _expected), do: nil
  defp intercept_error({:ok, value}), do: abs(value - @analytic_intercept)
  defp intercept_error(_result), do: nil

  # Diagnostic only: bypass the public threshold to measure the original
  # float64 normal equations through the rejected region, not a supported
  # pass result. Rank loss/nonfinite weights mean no finite diagnostic.
  defp unguarded(xs, degree, analytic, off_model) do
    v = Nx.tensor(Enum.map(xs, fn x -> Enum.map(0..degree, &:math.pow(x, &1)) end), type: :f64)
    gram = Nx.dot(Nx.transpose(v), v)
    e0 = Nx.tensor([1.0 | List.duplicate(0.0, degree)], type: :f64)
    weights = v |> Nx.dot(Nx.LinAlg.solve(gram, e0)) |> Nx.to_flat_list()

    if Enum.all?(weights, &is_number/1),
      do: {{:ok, dot(weights, analytic)}, {:ok, dot(weights, off_model)}},
      else: {:unavailable, :unavailable}
  rescue
    _error in [ArithmeticError, ArgumentError] -> {:unavailable, :unavailable}
  end

  defp dot(a, b), do: a |> Enum.zip_with(b, &Kernel.*/2) |> Enum.sum()
end
