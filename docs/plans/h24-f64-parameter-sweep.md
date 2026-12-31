# H2.4 f64 parameter sweep correctness

Outcome: explicit f64 deterministic `Estimator.batched_expectation/3` preserves scalar parameter precision and returns f64, using existing ordered scalar ensemble execution. This is not a vectorization speedup.

Context: Estimator facade/application execution. Additive experimental precision option, no changes to default f32, stochastic path, arbitrary builder invocation semantics, shape/error contracts, adapter port, provider envelope or dependencies.

Acceptance: native f64 values survive builder invocation; RY cos(theta) agreement within 1e-12 for high-significance values, including repeated elements and parallel vs sequential equality. Preserve f32 default and reject invalid rank as before. Effective nested precision and actual dtype are honored; do not widen actual f32 custom adapter results. Empty output follows Nx compatibility behavior. Run targeted tests, full CI/quality/Dialyzer and default numeric digest.

A subsequent independent slice will assess actual Nx.vectorize execution for homogeneous circuits; arbitrary builders retain existing scalar fallback.