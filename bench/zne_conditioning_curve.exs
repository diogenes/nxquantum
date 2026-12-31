alias NxQuantum.TestSupport.ZneConditioningStudy

# Recompute the fixed conditioning study; CI enforces its numerical gates.
Code.require_file("../test/support/zne_conditioning_reference.ex", __DIR__)
Code.require_file("../test/support/zne_conditioning_study.ex", __DIR__)

columns = [
  :id,
  :family,
  :degree,
  :points,
  :scales,
  :condition,
  :expected_accepted,
  :accepted,
  :off_model_accepted,
  :reason,
  :off_model_reason,
  :estimated_rejected_condition,
  :analytic_exact,
  :analytic_input_rounding,
  :analytic_qr_error,
  :analytic_public_error,
  :analytic_intercept_error,
  :analytic_ungated_error,
  :off_model_exact,
  :off_model_qr_error,
  :off_model_public_error,
  :off_model_ungated_error
]

format = fn
  nil -> ""
  xs when is_list(xs) -> Enum.map_join(xs, ";", &to_string/1)
  value -> to_string(value)
end

IO.puts(Enum.join(columns, ","))

for row <- ZneConditioningStudy.measure() do
  IO.puts(Enum.map_join(columns, ",", &format.(Map.fetch!(row, &1))))
end
