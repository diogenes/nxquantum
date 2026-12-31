# OpenQASM 3 interop corpus provenance

Generated with the complete pinned `bench/requirements-python-alternatives.txt`
(including Qiskit 2.6.1, `cirq-core` 1.7.0, PennyLane 0.45.1 and NumPy 2.5.4),
Python 3.12.16 on Linux x86-64. The generator verifies every installed pinned
version using `importlib.metadata.version`; `cirq` in `versions` denotes the
`cirq-core` distribution. `pip check` reported no broken requirements.

There are 35 synthetic, deterministic cases: three frameworks × three seeds
(1201, 1202, 1203) × widths 2, 4, 6, plus one asymmetric 3-qubit sequence
and one 3-qubit X-on-wire-0 basis sanity case per framework, and two terminal
measurement cases (Qiskit and PennyLane). Every seeded case includes all nine
supported gates. QASM files are UTF-8 exporter bytes, without filtering,
whitespace normalization, substitution, or expression rewriting.

- Qiskit: `qiskit.qasm3.dumps`, native `Statevector.from_instruction` before
  measurement, with wire 0 the least significant bit.
- Cirq: `cirq.QasmOutput(..., qubits=explicit_order, precision=17, version="3.0")`,
  with one-operation moments and explicit physical register order. Native
  `cirq.Simulator(dtype=np.complex128, split_untangled_states=False)` uses the
  same explicit qubit order (wire 0 most significant). The split option was
  disabled to avoid sub-ulp variation from reordering separable-state products;
  no amplitudes are rounded or normalized by the generator.
- PennyLane: native `default.qubit` statevector calculation through
  `qml.execute` and a `QuantumScript` with `qml.state()`, explicit device wires
  (wire 0 most significant). Native `qml.to_openqasm(..., wires=explicit_order,
  rotations=False, measure_all=..., precision=17)` emits OpenQASM **2**, not 3.
  Raw QASM2 is retained. Pinned Qiskit
  `qasm2.loads(raw, custom_instructions=qasm2.LEGACY_CUSTOM_INSTRUCTIONS)`
  then `qasm3.dumps` performs conversion. The documented legacy instruction
  list is necessary for the exporter’s `qelib1.inc` `swap`; the QASM2 text is
  not modified. The converted Qiskit statevector (before terminal
  measurements) is bit-reversed into the original PennyLane order and checked
  up to global phase, with maximum per-amplitude error ≤ 1e-12. All 12
  conversions passed, with maximum error 2.2887833992611187e-16. The checked-in
  reference is the original independent PennyLane complex128 state, not the
  converted Qiskit state.

Measurements are terminal complete computational-basis identity assignments;
references are premeasurement states. The corpus does not claim post-collapse
states, random measurement outcomes, or general OpenQASM language support.
`manifest.json` records physical wire order, reference representation order,
framework/seed, raw source SHA-256 (including QASM2 when applicable), exact
installed versions, and original complex128 state as `[real, imaginary]` pairs.

## Regenerate

From the repository root, using Python 3.12:

```sh
python3 -m venv /tmp/nxq-qasm-venv
/tmp/nxq-qasm-venv/bin/python -m pip install -r bench/requirements-python-alternatives.txt
/tmp/nxq-qasm-venv/bin/python -m pip check
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 PYTHONHASHSEED=0
first=$(mktemp -d)
second=$(mktemp -d)
/tmp/nxq-qasm-venv/bin/python bench/generate_open_qasm3_corpus.py --output "$first"
/tmp/nxq-qasm-venv/bin/python bench/generate_open_qasm3_corpus.py --output "$second"
diff -r "$first" "$second"
diff -r --exclude=README.md "$first" test/fixtures/open_qasm3
```

On the generation environment, both runs produced byte-identical manifests and
all raw source files. Manifest SHA-256:
`63ba143b6a9fef6dfd48de32a19b2bc9d4e3f621d919f7e281644c09a0af41f1`.
Byte identity was checked on the same environment; native complex128 results
may vary at low bits on different hardware or library builds. The independent
numerical test gates use explicit tolerances rather than requiring cross-host
floating-point bit identity.
