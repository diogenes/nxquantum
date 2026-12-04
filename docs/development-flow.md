# Development Flow

## 1) Setup
Use `mix` as the primary interface and `mise` for pinned toolchains.

```bash
mise trust
mise install
mix setup
```

## 2) Command Reference
- `mix test`
- `mix test.unit`
- `mix test.property`
- `mix test.arch`
- `mix test.domain_coverage`
- `mix test.features`
- `mix test.provider_smoke`
- `mix test.release_evidence`
- `mix quality`
- `mix dialyzer`
- `mix docs.build`
- `mix ci`

If shell activation is missing:

```bash
mise exec -- mix ci
```

## 3) Core Loop
1. Define or update behavior in `features/*.feature` with deterministic acceptance criteria.
2. Run `principal-architect-product-strategy` once on the implementation plan, before Builder work (criteria in 3.1). Confirm bounded-context ownership in `docs/bounded-context-map.md`.
3. Write failing tests first (feature steps in `test/features/steps/*_steps.ex`, unit/property/contract tests in `test/`).
4. Builder: implement the minimal change in domain/application first.
5. Verifier: CI gates (section 4).
6. Sync docs, examples, and roadmap references, then emit the handoff.

### 3.1) Plan Review Gate Criteria (`principal-architect-product-strategy`)
- Confirm user outcome and roadmap fit are explicit and measurable.
- Confirm bounded-context ownership and dependency direction are explicit.
- Confirm API stability impact and migration expectations are explicit.
- Confirm deterministic verification and benchmark evidence strategy exists before implementation.
- Record pass/fail plus risks in handoff `Plan review`.

## 4) Deterministic Quality Gates
- Baseline gate: `mix quality`
- Contract gate: `mix test.arch` and relevant provider contract suites
- Verification gate: `mix test.features`, `mix test.unit`, `mix test.property`, `mix test.domain_coverage`
- Release gate: `mix ci`

`mix test.domain_coverage` is a hard gate: all configured domain modules must be at `100.00%` line coverage.

Benchmark evidence is required for non-trivial performance work under `bench/` with fixed seeds and reproducible runtime settings.

## 5) PR Expectations
- State change intent (`feature`, `refactor`, `api change`, `performance`, `provider integration`, `release`).
- Include `principal-architect-product-strategy` review outcome and risk notes.
- List selected skills and resulting artifacts.
- Include deterministic evidence (tests/benchmarks/docs).
- Call out risks, assumptions, and next best step.

## 6) Specialized Flows
Use playbooks for specialized work:
- `docs/playbooks/topology-routing.md`
- `docs/playbooks/observability.md`
- `docs/playbooks/provider-release-hardening.md`
- `docs/playbooks/provider-contracts.md`
