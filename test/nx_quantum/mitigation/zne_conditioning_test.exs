defmodule NxQuantum.Mitigation.ZneConditioningTest do
  use ExUnit.Case, async: true

  alias NxQuantum.Circuit
  alias NxQuantum.Estimator
  alias NxQuantum.Mitigation
  alias NxQuantum.TestSupport.ZneConditioningReference, as: Reference
  alias NxQuantum.TestSupport.ZneConditioningStudy, as: Study

  test "independent reference agrees with hand-computed Gram 1-norm and fits" do
    result = Reference.exact([0.0, 1.0], 1, [[0.25, 0.75]])
    assert result.condition_ratio == {9, 1}
    assert result.intercepts == [0.25]
    assert {:ok, intercept} = Reference.qr([0.0, 1.0], 1, [0.25, 0.75])
    assert_in_delta intercept, 0.25, 1.0e-14

    assert %{condition_ratio: {1, 1}, intercepts: [0.5]} =
             Reference.exact([-2.0, 0.0, 4.0], 0, [[0.25, 0.5, 0.75]])

    noisy = [1.1, 1.9, 3.2, 3.9]
    x = [1.0, 2.0, 3.0, 4.0]
    assert %{intercepts: [exact]} = Reference.exact(x, 1, [noisy])
    assert {:ok, qr} = Reference.qr(x, 1, noisy)
    assert_in_delta exact, 0.1, 1.0e-14
    assert_in_delta qr, exact, 1.0e-14

    x = [-1.0, 0.0, 1.0, 2.0]
    values = Enum.map(x, &(0.25 - 0.5 * &1 + 0.125 * &1 * &1))
    assert %{intercepts: [exact]} = Reference.exact(x, 2, [values])
    assert {:ok, qr} = Reference.qr(x, 2, values)
    assert exact == 0.25
    assert_in_delta qr, exact, 1.0e-14
  end

  test "condition compares exact ratios without floating rounding at the policy boundary" do
    assert Reference.within?({100_000_000, 1}, 100_000_000)
    refute Reference.within?({100_000_000 * 1_000_000_000_000_000 + 1, 1_000_000_000_000_000}, 100_000_000)
  end

  test "study exercises both sides of guard on actual public pipeline" do
    rows = Study.measure()
    assert length(rows) == 316
    assert Enum.count(rows, & &1.expected_accepted) == 105
    assert Enum.sort(Enum.uniq(Enum.map(rows, & &1.degree))) == Enum.to_list(0..5)
    assert Enum.any?(rows, &(&1.accepted and &1.condition > 1.0e7))
    assert Enum.any?(rows, &(not &1.accepted and &1.condition < 3.0e8))
    assert Enum.any?(rows, &(&1.accepted and &1.condition == 1.0))

    assert_rows(rows)
  end

  if Code.ensure_loaded?(EXLA.Backend) do
    @tag timeout: 120_000
    test "native EXLA host result preserves its backend and portable conditioning regression" do
      assert {:ok, _} = Application.ensure_all_started(:exla)

      Nx.with_default_backend({EXLA.Backend, client: :host}, fn ->
        assert Nx.tensor([1.0], type: :f64).data.__struct__ == EXLA.Backend
        native_cases({EXLA.Backend, client: :host})
      end)
    end
  end

  if Code.ensure_loaded?(Torchx.Backend) do
    @tag timeout: 120_000
    test "native Torchx CPU result preserves its backend and portable conditioning regression" do
      assert {:ok, _} = Application.ensure_all_started(:torchx)

      Nx.with_default_backend({Torchx.Backend, device: :cpu}, fn ->
        assert Nx.tensor([1.0], type: :f64).data.__struct__ == Torchx.Backend
        native_cases({Torchx.Backend, device: :cpu})
      end)
    end
  end

  test "clustered scales use accurate intercept weights on the formerly failing bounded data" do
    # Existing Gram guard accepts these scales. The old normal-equation fit
    # was 3.486e-6 from the exact binary64-input fitted intercept.
    scales = [1.0, 1.0005]
    values = [0.7, -0.4]
    std_errors = [0.1, 0.2]
    assert {:ok, result} = pass(scales, 1, values: values, std_errors: std_errors)
    entry = List.last(result.metadata.mitigation_trace)
    assert %{intercept_ratios: [exact]} = Reference.exact(scales, 1, [values])
    assert Reference.error(entry.extrapolated_value, exact) <= 1.0e-8

    [x1, x2] = scales
    w1 = x2 / (x2 - x1)
    w2 = -x1 / (x2 - x1)
    expected_se = :math.sqrt(:math.pow(w1 * 0.1, 2) + :math.pow(w2 * 0.2, 2))
    assert_in_delta entry.std_error, expected_se, 1.0e-8
  end

  test "compact weight factorization reports a zero active pivot" do
    assert :rank_deficient = NxQuantum.Mitigation.LeastSquares.weights([[1.0, 0.0], [0.0, 0.0]])
  end

  test "large overdetermined degree-zero fit preserves mean and standard error" do
    count = 4096
    scales = Enum.map(1..count, &(&1 * 1.0))
    values = List.duplicate(0.25, count)
    assert {:ok, result} = pass(scales, 0, values: values, std_errors: List.duplicate(0.1, count))
    entry = List.last(result.metadata.mitigation_trace)
    assert_in_delta entry.extrapolated_value, 0.25, 1.0e-12
    assert_in_delta entry.std_error, 0.1 / :math.sqrt(count), 1.0e-12
  end

  test "numerically singular computed Gram matrix returns typed error" do
    assert {:error, %{code: :invalid_mitigation_input, reason: :ill_conditioned, degree: 1, condition_number: :infinity}} =
             pass([1.0, 1.00000001], 1)

    assert {:error, %{code: :invalid_mitigation_input, reason: :ill_conditioned, degree: 2, condition_number: :infinity}} =
             pass([1.0, 1.00000001, 1.00000002], 2)
  end

  test "a backend singular-solve exception is a typed fit refusal" do
    # BinaryBackend on Nx 1.1 reaches a zero pivot in the normalized
    # inverse solve; Torchx also signaled the same singular error in
    # the native study. Both are fit refusals.
    scales = [2.0, 2.00000001, 2.00000002]

    assert {:error, %{reason: :ill_conditioned, degree: 2, scales: ^scales, condition_number: condition}} =
             pass(scales, 2)

    assert condition == :infinity or (is_number(condition) and condition > 1.0e8)
  end

  test "finite scales that overflow Gram or Vandermonde return typed error" do
    for {scales, degree} <- [
          {[1.0e155, 2.0e155], 1},
          {[1.0e110, 2.0e110, 3.0e110, 4.0e110], 3},
          {[-1.7e308, 1.7e308], 1}
        ] do
      assert {:error,
              %{
                code: :invalid_mitigation_input,
                reason: :ill_conditioned,
                degree: ^degree,
                scales: ^scales,
                condition_number: :infinity
              }} = pass(scales, degree)
    end
  end

  test "unrepresentable integer scales and nonfinite atoms remain invalid input" do
    assert {:error, %{code: :invalid_mitigation_input, reason: :invalid_scales}} =
             pass([1, Integer.pow(10, 400)], 1)

    for atom <- [:nan, :infinity, :neg_infinity] do
      assert {:error, %{code: :invalid_mitigation_input, reason: :invalid_scales}} =
               pass([atom, 2.0], 1)

      assert {:error, %{code: :invalid_mitigation_input, reason: :invalid_values}} =
               pass([1.0, 2.0], 1, values: [0.1, atom])

      assert {:error, %{code: :invalid_mitigation_input, reason: :invalid_std_errors}} =
               pass([1.0, 2.0], 1, std_errors: [0.1, atom])
    end
  end

  if Code.ensure_loaded?(EXLA.Backend) or Code.ensure_loaded?(Torchx.Backend) do
    defp native_cases({backend, _options} = native_backend) do
      {:ok, estimate} = Estimator.run(Circuit.new(qubits: 1), observables: [:pauli_z], wire: 0)
      native = %{estimate | values: Nx.backend_copy(estimate.values, native_backend)}
      assert native.values.data.__struct__ == backend

      assert {:ok, output} =
               Mitigation.pipeline(native, [{:zne_poly_ls, scales: [1.0, 2.0], values: [0.7, 0.6]}])

      assert output.values === native.values
      assert Nx.tensor([1.0], type: :f64).data.__struct__ == backend

      fixtures = Study.native_fixtures()
      assert length(fixtures) == 15
      rows = Study.measure(fixtures, estimate: native, ungated: false)
      assert_rows(rows)
      assert Enum.count(rows, & &1.accepted) == 13

      # The former native determinant cutoff falsely rejected exactly these
      # full-rank cases even though their Gram condition is below 1e8.
      for id <- ["cluster-0.1-d3-n6", "signed-1.0-d5-n8"] do
        assert %{accepted: true, off_model_accepted: true} = Enum.find(rows, &(&1.id == id))
      end

      assert {:error, %{reason: :ill_conditioned, condition_number: condition}} =
               pass([1.0, 1.00000001], 1)

      assert condition == :infinity or (is_number(condition) and condition > 1.0e8)

      assert {:error, %{reason: :ill_conditioned, condition_number: :infinity}} =
               pass([1.0e155, 2.0e155], 1)

      assert Nx.tensor([1.0], type: :f64).data.__struct__ == backend
    end
  end

  defp assert_rows(rows) do
    for row <- rows do
      assert row.accepted == row.expected_accepted, row.id
      assert row.off_model_accepted == row.expected_accepted, row.id

      if row.accepted do
        assert is_number(row.analytic_public_error) and row.analytic_public_error <= 1.0e-8, row.id
        assert is_number(row.analytic_intercept_error) and row.analytic_intercept_error <= 1.0e-8, row.id
        assert is_number(row.analytic_qr_error) and row.analytic_qr_error <= 1.0e-8, row.id
        assert is_number(row.off_model_qr_error) and row.off_model_qr_error <= 1.0e-8, row.id

        assert is_number(row.off_model_public_error) and row.off_model_public_error <= 1.0e-8,
               "#{row.id}: off-model error #{row.off_model_public_error}"
      else
        assert row.reason == :ill_conditioned, row.id
        assert row.off_model_reason == :ill_conditioned, row.id
      end
    end
  end

  defp pass(scales, degree, opts \\ []) do
    {:ok, estimate} = Estimator.run(Circuit.new(qubits: 1), observables: [:pauli_z], wire: 0)

    options = Keyword.merge([scales: scales, degree: degree, values: List.duplicate(0.2, length(scales))], opts)
    Mitigation.pipeline(estimate, [{:zne_poly_ls, options}])
  end
end
