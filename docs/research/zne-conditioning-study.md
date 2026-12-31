# ZNE least-squares conditioning study (H2.7 R1, issue #39)

**Measured 2026-12-31, internal synthetic CPU reference.** Elixir 1.20.5,
OTP 29.1.3, Nx 1.1.0, BinaryBackend, four BEAM schedulers. No hardware,
no simulated measurement shots, no noise model or physical mitigation
effectiveness claim. H2.7 itself remains planned.

## Question and numerical references

For an unweighted degree-d least-squares fit, V[i,k] = x_i^k for
k = 0..d, f(0) = e₀ᵀc. The current experimental pass refuses a fit if the
estimated induced 1-norm condition κ₁(G) = ||G||₁ ||G⁻¹||₁ of G = VᵀV
exceeds 1e8. The induced 1-norm is the largest absolute column sum; it is
**not** in general the square of the Vandermonde 1-norm condition. The
squared-condition identity holds for the spectral norm in exact full-rank
arithmetic. A condition estimate is not a guarantee of absolute intercept
accuracy.

The [316-row measured CSV](zne-conditioning-curve.csv) uses the same
fixtures and tests as `test/nx_quantum/mitigation/zne_conditioning_test.exs`.
It spans degrees 0–5, 2–8 points, square and overdetermined fits,
close-spaced distinct scales (minimum step 1e-8), wide and shifted ranges,
irregular grids, and zero and negative scales (the current numeric
validator accepts them; this is not a claim they represent physical noise
scales). The exact Gram conditions range from 1 to 2.016e82. No hidden
randomness.

Two datasets on each scale grid:

- Analytic polynomial p(x) with intercept 0.25, degree d, alternating
  coefficients scaled by the largest absolute scale (minimum 1); this
  keeps supplied values bounded. Compare separately to the rounded-input
  exact fit and to the ideal intercept.
- Fixed bounded data [0.7, -0.4, 0.3, -0.2, 0.5, -0.1, 0.6, -0.3]
  truncated to the point count. The target here is the exact least-squares
  fit to these data, **not** the underlying noise-free observable. Some
  fitted intercepts are far outside [-1,1]; extrapolation amplification and
  model/shot bias are not arithmetic error.

The test-only reference uses exact ratios of the supplied **binary64**
scales and values (not their printed decimal strings), arbitrary-size
integer rational Gaussian elimination on G and G⁻¹, exact rational
condition comparison to 100000000 by cross multiplication, and exact
rational differences from each reported binary64 fit. Only reported
condition/intercept/error magnitudes are converted back to float. A
second, independent double-precision Householder QR directly transforms
the right-hand side and back-substitutes R, without forming normal
equations or calling Nx linear algebra. Closed-form constant, linear,
quadratic and noisy examples validate both references. The exact rational
oracle is decisive: the independent QR and production weight calculation
share the Householder family but solve different equations.

## Findings and correction

The #44 guard of 1e8 and its existing 1e-8 absolute analytic regression
tolerance are retained. All 105 accepted and 211 rejected classifications
agree with the exact Gram condition on this grid, before and after the
correction. The nearest accepted fixture has κ₁ = 8.661122e7 and nearest
rejected κ₁ = 1.2279212545280065e8, leaving a margin around the boundary.
A separate exact-ratio unit test checks the inclusive threshold without
floating-point rounding. Accepted degrees 0/1/2/3/4/5 have counts
6/48/25/16/7/3 respectively.

The original normal-equation solve met the analytic absolute tolerance
(maximum exact-input arithmetic error 6.689e-10, maximum difference from
p(0) 6.689e-10). **Ten accepted bounded off-model fixtures failed** the
same 1e-8 absolute arithmetic regression. Its worst error was 3.486e-6
at κ₁ = 6.405e7, whereas the independent double QR error was 1.014e-9.
Merely lowering the guard to 1e6 would pass this specific grid but reject
30 previously accepted fixtures. Instead keep the same guard and compute
weights via compact Householder QR: V = Q₁R, w = Q₁R⁻ᵀe₀; apply
stored reflectors in reverse order after the triangular solve, no full
points-by-points Q. The same weights propagate independent per-point
standard errors as sqrt(Σ wᵢ² σᵢ²). On this grid all 105 accepted
rounded-input analytic and off-model errors now meet 1e-8, all 211
rejected fits return typed `:ill_conditioned`. The maximum reference
input rounding on analytic data was 2.082e-14. Production analytic
arithmetic error 1.630e-13, ideal-intercept error 1.705e-13 and off-model
arithmetic error 1.014e-9. Independent double QR accepted maxima:
1.527e-13 analytic and 1.014e-9 off-model.

| Exact Gram κ₁ range (lower inclusive) | Points | Accepted | Old max off-model arithmetic error (ungated) | New max accepted off-model arithmetic error |
| --- | ---: | ---: | ---: | ---: |
| 1–<10 | 11 | 11 | 2.983e-17 | 4.441e-16 |
| 10–<1e3 | 21 | 21 | 6.102e-14 | 1.665e-15 |
| 1e3–<1e5 | 28 | 28 | 5.182e-11 | 1.367e-13 |
| 1e5–<1e7 | 28 | 28 | 4.685e-8 | 2.664e-11 |
| 1e7–<1e8 | 17 | 17 | 3.486e-6 | 1.014e-9 |
| 1e8–<1e10 | 28 | 0 | 1.847e-3 | — |
| 1e10–<1e14 | 41 | 0 | 8.794e2 | — |
| 1e14–<1e20 | 46 | 0 | 1.101e9 | — |
| 1e20–<1e40 | 81 | 0 | 5.000e17 | — |
| 1e40–<1e100 | 15 | 0 | 8.583e38 | — |

The ungated columns in the CSV are **diagnostic only**, the original
normal-equation weight computation without the public condition guard.
Its error columns exactly matched the previously measured public
normal-equation results for all 105 accepted rows on this host. For
rejected cases they illustrate the original arithmetic breakdown, not
public pass results; one of 211 rejected rows could not produce finite
normal-equation diagnostic weights and has blank fields. A large error
at high condition may combine Vandermonde rounding and the unstable
solve. The study validates the existing conservative threshold and
regression on this finite grid, not a maximum safe threshold, a universal
forward-error bound, or the accuracy of a physical ZNE experiment.

Finite scales with overflowed Vandermonde/Gram arithmetic or a
nonfinite/singular inverse now report typed invalid mitigation input
with reason `:ill_conditioned` and condition diagnostic `:infinity`
for unrepresentable conditions (finite over-limit estimates retain their
numeric diagnostic). Nx backends can either return a nonfinite inverse or
raise the specific singular-solve ArgumentError; both are normalized as
fit refusals, not unrelated backend exceptions. Distinct-but-numerically
singular Gram, huge finite scales and nonnumber Nx atoms have regression
tests; unrepresentable integer scales are `:invalid_scales`. Existing duplicate/degree and
nonnumber value/standard-error classifications are unchanged. This is
not universal overflow safety for arbitrary result-data magnitudes:
extremely large numeric values or standard errors can still overflow
subsequent weighted sums/variance; those are outside the fitted-scale
conditioning study.

## Backend-independent classical guard

Native Torchx 1.1.0's solve checks an absolute determinant epsilon of
1e-10 for double precision. Nx's inverse row-normalizes the Gram
matrix first; the determinant of that normalized matrix is not the
induced Gram condition number. Native CI exposed two otherwise valid
fixtures falsely refused by that additional cutoff:

| Fixture | Exact κ₁(G) | Absolute determinant of row-normalized Gram on portable CPU |
| --- | ---: | ---: |
| cluster-0.1-d3-n6 | 6.4796545923e7 | 1.9595804234e-12 |
| signed-1.0-d5-n8 | 5.2999920295e5 | 3.0014533162e-11 |

Accordingly the classical V, Gram and inverse check always runs on
explicit scoped BinaryBackend, even with an ambient EXLA or Torchx
default. This is an unconditional deterministic small-matrix guard on
already host scalar scale lists, not a conditional numerical fallback
or quantum state transfer. The previous process backend is restored,
and the native primitive result tensor is unchanged. The compact
float64 weight computation is also host-side. The same κ₁(G) threshold
and portable curve remain, rather than combining distinct backend
determinant refusal policies. As with any floating-point estimate,
arbitrarily near-boundary inputs are not guaranteed to classify like
exact arithmetic.

## Cost and reproduction

Compact QR adds O(n p²) arithmetic and O(n p + p²) working storage for
n points and p=d+1 columns. It does not materialize n×n Q (the portable
Nx QR implementation constructs full Q even for reduced output).
Immutable BEAM allocation overhead and Nx tensor buffers
are not bounded by this count; no peak RSS, GPU or universal performance
claim. The separate 4096-point constant fit regression checks the
mean and propagated standard error.

One local, shared-host synchronized baseline-vs-candidate comparison of
actual pass delegates (baseline exact main before #39), first call
separate, 9 alternating warm calls per case, deterministic analytic input
on scales 1..3. Warm medians in ms:

| Points | Degree | Old | New |
| ---: | ---: | ---: | ---: |
| 64 | 1 | 9.20 | 5.10 |
| 64 | 2 | 11.90 | 7.61 |
| 256 | 1 | 8.98 | 5.53 |
| 256 | 2 | 11.97 | 7.99 |
| 1024 | 1 | 11.84 | 8.72 |
| 1024 | 2 | 15.03 | 11.19 |
| 4096 | 1 | 25.62 | 23.24 |
| 4096 | 2 | 44.17 | 59.10 |

The largest case lost in this run. Largest value delta in these
well-conditioned cost fixtures 5.33e-14. First-call timings vary (64
points d1 121.7→16.2ms; 4096 points d2 28.7→131.5ms). No performance
guarantee; the reason for QR is stable arithmetic.

After the explicit portable guard and integration with H2.8, the
complete curve regenerated **byte-identically** to the recorded CSV.
Two further alternating nine-call measurements (same host; shared load)
confirm the cost tradeoff. Selected warm medians old→new ms in the two
runs: 64 d1 15.37→5.56 and 9.14→4.70; 1024 d2 17.14→11.66 and
13.99→11.73; 4096 d1 27.45→30.34 and 64.21→59.70; 4096 d2
42.61→47.81 and 72.62→112.89. Largest value delta remained 5.33e-14.
The larger d2 workload lost both times; the observed small-fit savings
and large-fit costs are environment-specific, not a universal speedup.

Reproduce the portable curve and cost study (redirect curve output if
desired; avoid conflating compiler logs with CSV):

```sh
MIX_ENV=test NXQ_ENABLE_EXLA=0 NXQ_ENABLE_TORCHX=0 mix run bench/zne_conditioning_curve.exs
MIX_ENV=test NXQ_ENABLE_EXLA=0 NXQ_ENABLE_TORCHX=0 mix run bench/zne_conditioning_cost.exs
mix test test/nx_quantum/mitigation/zne_conditioning_test.exs test/nx_quantum/mitigation/zne_extrapolation_test.exs
```

The normal ExUnit CI suite recomputes all 316 rows against the references,
asserts exact threshold classification and 1e-8 absolute accepted
intercept arithmetic errors (analytic and off-model), plus ideal
analytic intercept, independent reference agreement and typed refusals.
The committed CSV is a human-readable measured record, not a golden
snapshot that CI compares byte-for-byte. With optional native backends
enabled, an additional pipeline test with actual native result tensors and a
native process default exercises all ten formerly failing rows and the
representative condition boundary, constant, signed high-degree and
severe rejection fixtures. It verifies preservation of the result
tensor, restoration of the ambient backend, and correct classification
of both former Torchx false refusals. The Gram guard itself is
deliberately portable, not native. No external providers needed.
