# H2.4 float64 observability fix

## Outcome
Report the actual float64 evolution strategy and state backend; never label the complex128 path as the real-amplitude optimization, and never assume the default backend.

## Ownership and intent
State-vector adapter and simulator port metadata, additive experimental metadata correction. No numeric, public function signature, dependency or provider-envelope changes.

## Acceptance
1. A scalar f64 expectation on a real-gate/Pauli-Z circuit reports the executed complex128 path, not real_pauli_z, and matches the analytic result to 1e-12.
2. The reported state backend is derived from the state used in that same execution, including alternative backend when available.
3. A normal f32 call and cache-hit metadata remain unchanged; existing numerical, metadata and envelope snapshots pass.
4. Run targeted tests, full suite and quality gates; evaluate backend-specific evidence independently.
