# H2.8 OpenQASM 3 interop implementation plan

Goal: finish the experimental pure-Elixir OpenQASM 3 subset and prove a
researcher's exported circuit really executes on NxQuantum in both supported
precisions. This is correctness and interoperability, not a performance claim.

Owner: Interop Context (codec); the Circuit facade stays the public entry
point. No adapter/provider dependencies in the codec, new Mix dependencies,
runtime Python, default precision/backend change or provider submission.

Intent: feature, api change (experimental additive subset with a documented
SWAP normalization); stable contracts unchanged. Existing QASM output for
unmeasured circuits is byte-identical. Review roadmap H2.8 (semantic
equivalence up to global phase), H1.4 dense oracle, API stability and
development-flow. The narrow codec is preferred over a general parser or
external Python dependency.

## Contract and decomposition

1. Preserve the existing line-oriented OpenQASM 3.0/3, stdgates.inc, single
   named q array and literal angle grammar; accept safe finite fixed numeric
   pi expressions needed by actual exporters: signed pi, pi multiplied by a
   numeric literal (or vice versa), pi divided by a nonzero numeric literal.
   Optional whitespace and unary signs; no general expression evaluation,
   symbols, function calls, precedence grammar or dynamic variables. Return
   existing typed unsupported parameter error for out-of-subset/nonfinite
   expressions. Keep unsupported named registers and multiple registers typed.
2. Normalize imported SWAP(a,b) to CNOT(a,b), CNOT(b,a), CNOT(a,b). Existing
   export of manually constructed :swap remains unchanged. This explicitly
   changes the *experimental* imported operation list, because the existing
   simulator and gradient paths do not execute :swap directly. The H2.8 gate
   is semantic round-trip (dense unitary), not operation-list identity.
   No simulator changes or unsupported gate masquerading.
3. Import only terminal complete computational-basis measurement with one
   bit[n] c register and matching q width. Support c = measure q; and the
   complete unique identity indexed assignments c[i] = measure q[i]; (any
   order) with no gates after the first measurement. Reject missing/mismatched
   declaration, partial/repeated/nonidentity/mixed/mid-circuit measurements,
   unused bits, additional classical registers, resets/control flow/custom
   definitions. Preserve exact supported measurement *intent* via
   circuit.metadata[:qasm_measurement] = :terminal_all, separate from the
   Pauli-observable circuit.measurement field. Export defaults to preserving
   imported intent; measure: false cannot silently discard it, returns typed
   error. Export canonical full-register form even for indexed source.
   Ordinary unmeasured circuit default false and explicit true unchanged.
   Expectations are of the pre-measurement state; no collapse or automatic
   joint counts. Existing sampler is single-wire and explicit; no claim of
   sampling imported register. Test metadata through Circuit.add_gate/bind
   and re-export (new operations remain before terminal measurement).
4. Corpus generator and offline harness: pinned requirements from
   bench/requirements-python-alternatives.txt; Qiskit 2.6.1 QASM3 raw
   qasm3.dumps, Cirq 1.7.0 explicit QASM3 and precision 17 (raw output),
   PennyLane 0.45.1 native QASM2 QuantumScript exporter with explicit
   wire order/precision, retain raw QASM2 and use pinned Qiskit QASM2 loader
   to QASM3 exporter; no claim of PennyLane native QASM3. Simulate original
   native circuits independently in complex128 and preserve unmodified
   raw source and exact exporter version, seed, case width, reference state,
   endianness and SHA-256. Verify conversion numerically against original
   PennyLane state. Make every wire meaning explicit in all exports;
   no whitespace or expression rewriting before import.
5. Each corpus case has one QASM3 source consumed by offline ExUnit and
   reusable interop harness; no re-encoding gates on the NxQuantum route.
   Keep existing H1.3 timed performance harness and #39 unrelated study
   untouched; the corpus is a separate correctness lane.
   Cover all supported gates and asymmetric wire-order fixture
   x(2), h(0), cx(2,1), y(1), swap(0,2), x(0); fixed seeds
   1201, 1202, 1203 at widths 2, 4, 6 in each framework with bounded depths
   and genuinely float64 angles. Add terminal measured fixture(s) and
   unsupported construct fixtures, including malicious/injection-like
   fixed angle text, unknown gate, include, control, reset, partial/wrong
   classical measurements. Never compare post-measurement random state.

## Acceptance and implementation order

- [ ] Build red tests in existing import suite for literal/constant expressions
  including high-significance pi*decimal, signed pi, decimal*pi, pi/2, negative
  and exponent, whitespace, zero division, overflow, unsupported operators,
  identifiers and calls. Old pi/2 assertion intentionally changes; retain
  rejection of genuinely unsupported symbolic angle. Run targeted before/after.
- [ ] Tests for SWAP lowering: exact expected CNOT order and wires; original
  manual SWAP text unchanged; three seeded round-trip dense unitary property
  (up to six qubits, 36 existing cases) remains. Verify actual f32/f64 engines
  on nonadjacent/reversed wire cases against independent exporter states.
- [ ] Tests for bit declaration before/after qubit, full register and complete
  indexed measurements, invalid/unsupported declarations and unsupported
  mid-circuit, repeated, partial, permuted or mixed measurement. Ensure typed
  errors name construct + source line/statement, no silent drops. Preserve
  intent across re-export, no Pauli conflation or accidental metadata from
  options. Test explicit false error and old measurements/outputs.
- [ ] Generate corpus via pinned Python env, save deterministic provenance and
  source files at test/fixtures/open_qasm3/; generator under bench. Compare raw
  Py framework native state to exact converted QASM2->3 state where possible
  without unpinned importer. Pin and check package versions; regenerate twice
  and compare source/state/hash. No benchmark result dump.
- [ ] Offline ExUnit validates SHA/provenance, actual complex state
  evolution (f32 StateVector.apply_gates, f64 Float64Path.evolve), and public
  Circuit.from_qasm -> Estimator expectation on measured and unmeasured
  circuits, with exact f32/f64 output types. Wire 0 is LSB in production,
  Qiskit LSB and Cirq/PennyLane wire order MSB; reindex explicitly before
  phase alignment. Compare max per-amplitude absolute error <= 1e-6 f32,
  <= 1e-10 f64, reject orthogonal states rather than hiding mismatch with
  fidelity, check norm. Re-export/import and dense phase equivalence.
  Native host selected-profile compiled state checks for representative
  imported fixtures; GPU not claimed.
- [ ] Sync Circuit/API docs, README, CHANGELOG Unreleased, detailed subset and
  reproduction docs. Keep H2.8 status in progress until independent code and
  interop review and all checks complete. Do not claim full language support,
  QASM3-native PennyLane, universal framework support, post-measurement state
  or joint counts.
- [ ] Exact head local mix quality, domain coverage 100%, full native EXLA host,
  Nx 1.0 floor, default portable digests/envelope snapshots unchanged, and
  all hosted jobs green. Independent reviewer checks immutable final head
  and generation evidence. Root owns readiness and merge.

Risks: one-statement-per-line parser is intentionally a subset; malformed
syntax must not become accepted. Raw exporter version/precision may differ
from expectations: inspect actual output before adapting parser; do not
preprocess to hide unsupported constructs. If pinned packages unavailable,
report the provenance blocker rather than fabricate fixtures or silently
substitute versions. Explicit terminal measurement semantics are deliberately
narrow; extending sampler semantics is not included. The f32 tolerance
applies only to bounded corpus circuits, not deep circuits generally.
