# OpenQASM 3 interoperability (experimental subset)

The unreleased H2.8 codec provides a pure-Elixir import/export route for a
deliberately small subset of OpenQASM 3. It does not use Python at runtime,
change the default simulator, or implement OpenQASM's general language.

## Import, estimate, and export

```elixir
qasm = """
OPENQASM 3.0;
include "stdgates.inc";
qubit[2] q;
h q[0];
ry(pi/2) q[1];
cx q[0], q[1];
"""

{:ok, circuit} = NxQuantum.Circuit.from_qasm(qasm)
{:ok, value} =
  NxQuantum.Estimator.expectation_result(circuit,
    observable: :pauli_x, wire: 1, precision: :f64
  )
{:ok, exported} = NxQuantum.Circuit.to_qasm(circuit)
```

The `precision: :f64` option is experimental deterministic state-vector
estimation. Default expectations remain f32; angles are imported as BEAM
float literals and serialized as shortest round-trip floats.

## Supported grammar

- First statement: `OPENQASM 3.0;` or `OPENQASM 3;`. One statement per
  line, ending in a semicolon, with optional `//` comments, blank lines,
  LF or CRLF. The only supported include is `stdgates.inc`.
- One array `qubit[n] q;` with positive decimal width, zero-based indexed
  wires, and no additional or differently named registers.
- `h`, `x`, `y`, `z` on one wire; `rx(theta)`, `ry(theta)`,
  `rz(theta)` on one wire; `cx`, `swap` on two distinct wires.
- Rotation angles: finite signed decimal numeric literals (including
  scientific notation), signed `pi`, `pi * decimal` or
  `decimal * pi`, and `pi / nonzero_decimal`. The numeric operands and
  `pi` may carry a sign; whitespace around products and quotients is
  accepted. Examples: `-pi`, `pi/2`, `pi*-0.5181101686196197`,
  `0.12345678901234567*pi`, `1e-3`. No arbitrary expressions, variables,
  function calls, parentheses within an angle, division by zero or
  nonfinite arithmetic.
- Optional `bit[n] c;` (same positive width as the quantum register; before
  gates, either declaration order), followed by a complete terminal
  computational-basis identity measurement:

```qasm
c = measure q;
```

  or one indexed assignment per wire, once each in any order:

```qasm
c[1] = measure q[1];
c[0] = measure q[0];
```

  No subsequent non-measurement statements; partial, duplicate, mixed,
  swapped-bit, undeclared, mid-circuit and unused classical declarations
  are not supported.

The parser lowers an imported `swap q[a], q[b];` to
`cx q[a], q[b]; cx q[b], q[a]; cx q[a], q[b];`. This is an exact unitary
identity that allows the existing f32 and f64 engines to execute it. It is
an explicit experimental operation-list normalization, not text preservation.
Export of a manually constructed SWAP still prints SWAP. Export after
import emits the canonical CNOT sequence.

## Measurement contract

Imported complete terminal measurement is represented as
`circuit.metadata[:qasm_measurement] == :terminal_all`; the distinct
Pauli-observable `circuit.measurement` field remains nil. The intent is for
computational-basis identity mapping in the circuit's **current wire
indexing**. Export without options preserves it, emitting canonical
full-register syntax. `measure: true` still requests that syntax on an
unmeasured circuit. Explicit `measure: false` on an imported measured
circuit returns a typed error; the codec never removes its terminal intent.
A circuit with a Pauli-observable measurement still cannot be exported.

Estimator and state evolution operate on the **pre-measurement state**;
there is no automatic collapse, joint-register sampling, classical
control, or hardware execution of imported measurement instructions.
The existing single-wire Sampler needs its usual explicit options and is
not a full-register count simulator. Topology rerouting has a separate
physical-layout report; this metadata does not automatically translate
logical output bits through a routing permutation. Ordinary gate edits
and optimizer passes preserve terminal intent at the end of the circuit.

## Typed failures

`{:error, %{code: :invalid_qasm, reason: ..., line: ..., statement: ...}}`
identifies malformed syntax or invalid wires. Missing required declarations
at EOF may have no source line. A construct outside the subset returns
`{:error, %{code: :unsupported_qasm_construct, construct: ..., ...}}`.
The import error includes source line and statement where applicable;
unsupported gates and angles include their name/text. Examples:
`construct: :gate` for CCX, `:unsupported_parameter` for `sin(pi)`,
`:measurement` for partial/nonterminal/wrong mapping, `:classical_bits`
for an extra or incompatible bit declaration, `:include` for another include,
`:reset`, `:if`, `:gate_definition`. No general language parser, arbitrary
register names, custom gates, reset, loops, barriers, delay, dynamic
measurement, aliases or symbolic bindings.

## Reproduce the offline interoperability corpus

Fixtures are raw files under `test/fixtures/open_qasm3/` with a manifest
of framework versions, seeds, exact source SHA-256, source wire order,
and independent complex128 pre-measurement state amplitudes. Pinned
Qiskit 2.6.1 emits native QASM3; Cirq 1.7.0 emits native QASM3 with explicit
version and precision 17; PennyLane 0.45.1 emits **QASM2**, which is preserved
and converted by pinned Qiskit's QASM2 loader (documented legacy custom
instruction set for qelib1.inc SWAP) and QASM3 exporter. The conversion is
checked against the original PennyLane state, not used as its reference.
There is no claim that PennyLane natively exports QASM3.

Regeneration requires a separate Python virtual environment, not a Mix or
runtime dependency:

```sh
python3 -m venv .venv-bench
.venv-bench/bin/python -m pip install -r bench/requirements-python-alternatives.txt
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 PYTHONHASHSEED=0
.venv-bench/bin/python bench/generate_open_qasm3_corpus.py
```

See the generator and corpus README for exact flags and provenance. The
offline acceptance runner needs only Elixir and the committed source files:

```sh
NXQ_QASM_CORPUS_REPORT=1 MIX_ENV=test mix test test/nx_quantum/interop/open_qasm3_corpus_test.exs
MIX_ENV=test mix test test/property/qasm_round_trip_property_test.exs
```

It checks source hashes, imports the raw source, evolves the actual portable
complex64 and complex128 engines, checks public Estimator expectations
against an independent dense Pauli oracle, and re-exports/re-imports. NxQuantum
and Qiskit use wire 0 as the least-significant basis-index bit; Cirq/PennyLane
references with explicit wire order use wire 0 as the most-significant bit.
The runner reindexes before aligning a nonzero overlap's global phase and
compares maximum absolute per-amplitude error (f32 <= 1e-6, f64 <= 1e-10)
and norm. Orthogonal states fail; fidelity alone is insufficient.
The native EXLA host lane also checks actual selected host state for
asymmetric imports. No GPU or post-measurement outcome claim.

The corpus spans 35 supported entries (three fixed seeds at widths 2, 4,
6 in each framework, asymmetric and wire-0 basis sanity cases, and terminal
measurement cases). The separate hand-authored unsupported corpus verifies
typed errors. The existing 36 fixed-seed dense unitary round-trip cases
remain. The source corpus is a correctness lane; each NxQuantum run consumes
the actual QASM3 file, not a re-encoded gate list. The prior timed H1.3
Python benchmark is not migrated or presented as a QASM3 importer benchmark.
