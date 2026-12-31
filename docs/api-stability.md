# API Stability

This document declares stable vs experimental API surfaces.

## Stable Surface

These modules/functions are expected to remain contract-stable until an `api change` says otherwise:

1. `NxQuantum.Circuit.new/1`
2. `NxQuantum.Circuit.bind/2`
3. `NxQuantum.Circuit.expectation/2` (returns `{:f, 32}`; accuracy floor in `docs/backend-support.md`, "Numerical Precision")
4. `NxQuantum.Gates` pipe-friendly gate constructors (`h`, `x`, `y`, `z`, `rx`, `ry`, `rz`, `cnot`)
5. `NxQuantum.Runtime.supported_profiles/0`
6. `NxQuantum.Runtime.profile!/1`
7. `NxQuantum.Runtime.resolve/2`
8. `NxQuantum.Estimator.expectation/2`
9. `NxQuantum.Estimator.expectation_result/2`
10. `NxQuantum.Estimator.run/2`

## Experimental Surface

These are available but may evolve without an `api change`:

1. `NxQuantum.Grad.value_and_grad/3`
2. `NxQuantum.Compiler.optimize/2`
3. `NxQuantum.Kernels.matrix/2`
4. `NxQuantum.Sampler.run/2`
5. `NxQuantum.ProviderBridge.run_lifecycle/3`
6. `NxQuantum.Observability.fingerprint/2`
7. `NxQuantum.Transpiler.run/2`
8. `NxQuantum.Mitigation.pipeline/2`
9. `NxQuantum.ProviderBridge.submit_job/3`
10. `NxQuantum.Observability.portability_delta/2`
11. The `observability: [enabled: boolean, adapter: module]` option of `NxQuantum.ProviderBridge.run_lifecycle/3`
12. The provider adapter modules passed as the first argument to `NxQuantum.ProviderBridge` functions: `NxQuantum.Adapters.Providers.IBMRuntime`, `AwsBraket`, `AzureQuantum` and `GoogleQuantumAI`
13. The `NxQuantum.ProviderBridge.ProviderError` fields `code`, `reason` and `metadata.missing_keys`, and the `NxQuantum.ProviderBridge.Result` fields (`job_id`, `state`, `provider`, `payload`, `metadata` and the identifier fields), except the contents of `metadata`
14. The `NxQuantum.Ports.ObservabilityEmitter` behaviour, when you implement it in your own code. Its callbacks may change.
15. Envelope serialization and notebook-used result fields: `NxQuantum.ProviderBridge.Serialization.to_external_map/1` and `from_external_map/1`; the `counts` field of the `NxQuantum.Sampler.run/2` result; and, for `NxQuantum.Transpiler.run/2`, the `operations` field of the routed circuit and the `inserted_swaps` and `added_swap_gates` fields of the report
16. `NxQuantum.Circuit.to_qasm/2` and `Circuit.from_qasm/2` (H2.8, additive experimental API). The pure-Elixir [OpenQASM 3 subset](open-qasm3-interop.md) uses one `qubit[n] q;` register, `stdgates.inc` H/X/Y/Z, RX/RY/RZ, CX and SWAP, and scalar numeric or restricted finite pi angles on import. Export prints shortest round-trip float literals (a stored f32 `0.1` widens to `0.10000000149011612`, deterministically). Imported SWAP explicitly normalizes to three CNOTs; the experimental operation list may differ, but its unitary is equivalent. Existing manual SWAP export is unchanged. `measure: true` exports `bit[n] c;` and full-register terminal identity measurement. Import retains complete terminal identity measurement as `metadata[:qasm_measurement] = :terminal_all` (not the Pauli observable); export preserves it by default and rejects explicit `measure: false` to prevent loss. Estimator computes on the pre-measurement state, not joint counts or collapse. Unsupported constructs return `{:error, %{code: :unsupported_qasm_construct, construct: ..., ...}}` (e.g. `:gate`, `:unsupported_parameter`, `:unbound_parameter`, `:non_scalar_parameter`, `:non_finite_parameter`, `:non_real_parameter`, `:observable_measurement`, `:measurement`, `:classical_bits`, `:include`, `:multiple_registers`, `:register_name`); malformed input returns `:invalid_qasm` with a reason. No arbitrary QASM compatibility claim; see the precise grammar, errors and corpus evidence in the linked guide.
17. `NxQuantum.Noise.Channel` (Kraus channel constructors, including `kraus/1`) and `NxQuantum.Noise.Model` (gate and qubit noise maps). Added as H2.5 domain types: no executor uses them yet, and the scalar `noise:` option is unchanged. Change intent: `api change` (additive), experimental tier.
18. The mitigation pass names `:zne_richardson` and `:zne_poly_ls` in the `NxQuantum.Mitigation.pipeline/2` pass type. Declared `api change` (additive), experimental tier. Item 17 is the H2.5 noise domain types, listed above.
19. The `:nx_quantum, :state_vector_structure_cache_max_bytes` application configuration key (byte budget of the state-vector structure cache, default 512 MiB; `lib/nx_quantum/adapters/simulators/state_vector/cache.ex`). Setting it changes memory use, not simulation results. Non-integer or negative values fall back to the default.


Items 4 to 16 and items 18 and 19 are listed here so that the tier is explicit. Item 17 is listed on the same basis; it was never on the stable surface. This is a documentation statement, not a promotion: nothing moved to the stable surface, and these items stay experimental until the owner decides otherwise under an `api change` intent.

The AI tool-contract surface is declared experimental as item 21. It is a separate numbered list so that it keeps the number 21:

21. `NxQuantum.AI` (the tool-contract surface: `NxQuantum.AI.run_tool/2` and its request and result envelopes). The tier is experimental. The `schema_version: "v2"` success envelope is the first versioned break under this tier: an `api change`, recorded in CHANGELOG `[Unreleased]` (schema v1 to v2 for success envelopes; the error envelope stays `"v1"`). Tool names and request envelopes are unchanged.

Item 20 is listed on its own, so that items 16 to 19 stay unused:

20. The `metadata.simulation` field of the `NxQuantum.Estimator.run/2` result, with its `method`, `evolution_path`, `state_backend` and `expectation_path` fields (KG-20). It is additive and never changes numeric results. `state_backend` is a neutral label (`:portable`, `:compiled`, `:other`, `:mixed`), not an Nx module. The field is documented in `docs/backend-support.md`, "Evolution Path Metadata". Change intent: api change (additive for the Estimator result; additive optional callbacks on the simulator port; state_backend is now a neutral label :portable, :compiled, :other, :mixed), experimental tier, owner: user, accepted 2026-11-26.

Not listed on purpose: `metadata.transport` of a provider result. It is built by an internal module and typed only as `map()`, so no notebook or caller should rely on its keys.

Experimental does not mean untested. The notebooks under `examples/livebook/` use several of these items, and `test/nx_quantum/livebooks_test.exs` runs them (`docs/livebook-tutorials.md`). A notebook that passes shows the current behavior, not a stability promise.

## Contract Policy

1. Stable API contract changes require:
   - docs update,
   - explicit acceptance mapping,
   - compatibility/migration note in release notes.
2. Experimental APIs may evolve, but must keep deterministic typed error behavior.
3. Public API contract tests live in:
   - `test/nx_quantum/public_api_contract_test.exs`

## Option Validation (KG-25, phase 1)

Applies to the top-level keyword options of `NxQuantum.Estimator.run/2`, `NxQuantum.Estimator.expectation_result/2`, and `NxQuantum.Sampler.run/2`. `NxQuantum.Estimator.expectation/2` and `NxQuantum.Circuit.expectation/2` go through the same check, because they call `expectation_result/2`.

1. Each call checks every top-level key against the allow-list in `lib/nx_quantum/option_keys.ex`. The Estimator list covers every key read on the estimator path, including the simulator's cache and concurrency keys (KG-22). The Sampler list covers the keys `Sampler.run/2` reads.
2. An unknown key does not change the computation. The call returns the result it returned before, logs one `Logger.warning` that names the keys, and, when the result has a `metadata` map (`Estimator.run/2` and `Sampler.run/2`), adds `metadata.unknown_options`, the unknown keys in order of appearance. The entry is absent when no key is unknown. `expectation_result/2` returns a tensor and has no metadata, so it only logs.
3. Phase 2, in a later minor release, returns a typed error for an unknown key, with a CHANGELOG migration note. Until then, a misspelled key is ignored, as it was before this rule.
4. A change that starts reading a new top-level option adds its key to the allow-list in the same change. Otherwise callers get a false warning.
5. Not checked in phase 1: the nested contents of `noise:` and `backend_opts:`, `Estimator.batched_expectation/3`, `Sampler.batched_run/3`, and `Estimator.sampled_expectation_from_counts/2`.

## Envelope Compatibility Policy (external provider envelopes)

Applies to job, result, and error envelopes produced by `NxQuantum.ProviderBridge.Serialization.to_external_map/1`.

1. Golden snapshots of every core provider's envelopes live in `test/fixtures/contracts/envelopes/`. Any byte change fails `test/nx_quantum/contracts/envelope_snapshot_test.exs`.
2. A shape or meaning change requires a `schema_version` bump and a CHANGELOG entry. Regenerating snapshots without a version bump is a contract violation.
3. Additive fields inside `v1` are allowed only when the snapshot is regenerated in the same change and the CHANGELOG lists the new field. Consumers must ignore unknown fields.
4. Consumers resume persisted envelopes through `Serialization.from_external_map/1`. It accepts `v1` only and returns typed errors for unknown versions, types, states, codes, and operations. It never creates atoms from input.
5. Round trip contract: `to_external_map(from_external_map(map)) == map` for every snapshot. Test: `test/nx_quantum/contracts/envelope_decode_test.exs`.
6. The provider field is kept as its external string id. The adapter module is not part of the envelope; callers pass the adapter when resuming a job.
7. To regenerate snapshots deliberately: `NXQ_UPDATE_SNAPSHOTS=1 mix test test/nx_quantum/contracts/envelope_snapshot_test.exs`.

Known consumer: FluxQ (separate project) reads these envelopes unchanged and gates releases on the snapshot files (its G2 gate).

## Empty observable compatibility

`Estimator.run(circuit, observables: [])` depends on the installed Nx version. On Nx 1.0 it raises `RuntimeError` (`cannot build empty tensor`), as in the 0.11.0 implementation. On Nx 1.1 it returns an empty `{:f, 32}` tensor by default, or an empty `{:f, 64}` tensor for explicit deterministic `precision: :f64`. Use a non-empty observable list when supporting Nx 1.0; no change to this behavior is implied by the dependency floor.

## Dependency Policy

1. NxQuantum tracks the latest stable Nx ecosystem and Elixir/OTP releases. This is checked at each minor release cut (`docs/release-process.md`).
2. Raising the major floor of a runtime dependency is an `api change`, with a CHANGELOG migration note (example: `nx ~> 1.0` in `[Unreleased]`).
3. Removing an unused optional dependency relaxes constraints and is not breaking (example: `axon`, dropped in H1.6 PR-A).
4. Optional backend requirements (`exla`, `torchx`) are env-gated in `mix.exs` when `mix hex.build` runs. A package built with `NXQ_ENABLE_EXLA=0` carries no `exla` requirement, and one built with `NXQ_ENABLE_TORCHX` unset or `0` carries no `torchx` requirement (`torchx` defaults off, `exla` defaults on). `.github/workflows/release.yml` sets both to `"0"` for its dry run, so that dry-run package carries neither. The effective version floor reaches consumers through `nx`. Do not assume an optional requirement is published.

### EXLA 1.0 dependency resolution

A consumer using EXLA 1.0.0 may resolve its `fine ~> 0.1` requirement to Fine 0.2.0, which fails to compile the EXLA native extension. For the EXLA 1.0 line, add `{:fine, "~> 0.1.0"}` to the consumer's dependencies to constrain resolution to Fine 0.1.x. A local CPU smoke test with Nx/EXLA 1.0.0 and Fine 0.1.6 passed. Do not apply that constraint to EXLA 1.1, which requires Fine 0.2.x. The consumer must declare the backend it uses; a dry-run package built with both backend flags off does not declare either backend.

## Experimental precision option (H2.4)

Experimental: the built-in state-vector adapter accepts `precision: :f32 | :f64` (default `:f32`) with `Circuit.expectation/2`, scalar `Estimator.expectation/2`, deterministic `Estimator.run/2` and deterministic `Estimator.batched_expectation/3`. `:f64` uses a self-contained complex128 path for `h`, `x`, `y`, `z`, `rx`, `ry`, `rz`, `cnot` and Pauli observables; a nonempty observable batch reuses one evolved state and returns an ordered float64 tensor. It bypasses the evolved-state cache. As elsewhere in adapter options, a nested `backend_opts[:precision]` takes precedence over the top-level precision. Deterministic results are float64 only when effective precision is `:f64` and the simulator actually returns float64; a custom adapter returning float32 is not widened and claimed as float64. Nonempty f64 state-vector runs reject non-nil shots with `ArgumentError`. The deterministic scalar and observable-batch complex128 paths compile on an available selected EXLA runtime client; when no such client is selected or available, they follow the process-local Nx default backend. Existing fallback and error policy remains unchanged. A deterministic f64 parameter sweep preserves the supplied scalar input dtype and returns float64 if every actual scalar result is float64. The ordered scalar ensemble is the default. Experimental `batch_evolution: :vectorized` requests explicit `Nx.vectorize` state evolution for deterministic f64 sweeps. This opt-in assumes a pure circuit builder: compatible rows are built/prepared once in order before simulation, instead of interleaving building and scalar evaluation; builder exceptions surface during that preparation phase. The prepared prefix is evaluated in scalar order before a later typed preparation error is returned, so an earlier computation fault is not hidden. The optional simulator-port capability may decline. For an available selected EXLA runtime client, the built-in vectorized path declines and evaluates the prepared rows through the compiled scalar path rather than silently ignoring the selected profile. The vectorized callback itself remains process-default execution. Homogeneous supported state-vector circuits, identical resolved adapter options and measurement, an actual supported process-local backend (BinaryBackend or explicit EXLA `:host`) and a sweep of 2–4096 rows and a main complex128 state payload no larger than 64 MiB are required by the built-in path. Heterogeneous, unsupported or over-budget rows are evaluated from the already prepared circuits in scalar order; custom adapters without the optional capability, explicit parallel/stochastic/default f32 requests stay scalar. A vectorized calculation error is not hidden by fallback. The row-count guard precedes prebuilding; the byte cap is a main-state payload estimate, not peak RSS, builder memory, or accelerator allocation. Returned tensor/error shapes are unchanged; vectorization is not guaranteed or a general cross-backend speed claim. Stochastic/noise fallback and Sampler paths do not promise float64. Default f32 behavior is unchanged.

## Experimental adjoint precision (H2.4 deliverable 5)

`Grad.value_and_grad/3`, with `mode: :adjoint`, accepts `precision: :f32 | :f64`.
The gate-local adjoint reconstructs the forward state by inverse unitary
evolution while propagating the cotangent; it does not store every forward
state or construct full-system gate matrices. The working state count is
independent of circuit depth, with constant-size gate-local operations and
state-sized tensor temporaries. O(L + parameter_count) circuit/gradient
metadata is retained, where L is the number of gates.

With no precision option, f64 input or rotation tensors select complex128;
otherwise evolution uses complex64. An explicit option overrides that
inference. Select `:f64` and construct parameters as f64 tensors for
double-precision accuracy; the supplied objective function separately
controls the returned value and should also use f64 for comparisons. The
returned gradient remains f64 and has the same shape as the input
parameters.

Adjoint mode requires a circuit builder with one independent rotation
(`rx`, `ry`, or `rz`) per flattened parameter in gate order. The existing
rotation-count mismatch check does not infer shared parameters or arbitrary
transformations: callers must respect this mapping. The supported fixed
gates (H, X, Y, Z, CNOT) and Pauli observables are unchanged. Unsupported
precision raises `NxQuantum.Grad.Error` with code `:unsupported_precision`.
