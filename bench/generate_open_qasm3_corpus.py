#!/usr/bin/env python3
"""Generate raw, pinned OpenQASM interop fixtures and native premeasurement states.

No exporter text is rewritten. Install the full sibling requirements file first.
Run twice to different --output directories and diff them to verify determinism.
"""

import argparse
import hashlib
import importlib.metadata
import json
import random
from pathlib import Path

import cirq
import numpy as np
import pennylane as qml
from qiskit import ClassicalRegister, QuantumCircuit, qasm2, qasm3
from qiskit.quantum_info import Statevector

FRAMEWORKS = ("qiskit", "cirq", "pennylane")
PINS = {"qiskit": "2.6.1", "cirq": "1.7.0", "pennylane": "0.45.1"}
DISTRIBUTIONS = {"qiskit": "qiskit", "cirq": "cirq-core", "pennylane": "pennylane"}
SEEDS = (1201, 1202, 1203)
WIDTHS = (2, 4, 6)
ASYMMETRIC = [("x", (2,), None), ("h", (0,), None), ("cx", (2, 1), None),
              ("y", (1,), None), ("swap", (0, 2), None), ("x", (0,), None)]
GATE_NAMES = ("h", "x", "y", "z", "rx", "ry", "rz", "cx", "swap")


def verify_pins(requirements):
    pinned = {}
    for line in requirements.read_text(encoding="utf-8").splitlines():
        line = line.partition("#")[0].strip()
        if not line:
            continue
        name, version = line.split("==", 1)
        installed = importlib.metadata.version(name)
        if installed != version:
            raise RuntimeError(f"{name} {installed} does not match required {version}")
        pinned[name] = installed
    versions = {name: pinned[distribution] for name, distribution in DISTRIBUTIONS.items()}
    if versions != PINS:
        raise RuntimeError(f"unexpected framework pins: {versions}")
    return versions, pinned


def seeded_gates(seed, width):
    """Same deterministic gate sequence in each native framework, no QASM re-encoding."""
    rng = random.Random(seed * 100 + width)

    def operation(name):
        if name in ("cx", "swap"):
            wires = tuple(rng.sample(range(width), 2))
        else:
            wires = (rng.randrange(width),)
        angle = rng.uniform(-2.7, 2.7) if name in ("rx", "ry", "rz") else None
        return name, wires, angle

    # Every case covers the supported gate set, then additional seeded mixing.
    # The opening H/RX/RY sequence ensures nontrivial phase and amplitudes.
    names = ["h", "rx", "ry", "rz", "cx", "x", "y", "z", "swap"]
    names.extend(rng.choice(GATE_NAMES) for _ in range(7))
    return [operation(name) for name in names]


def native_qiskit(width, gates, measured):
    circuit = QuantumCircuit(width)
    for name, wires, theta in gates:
        gate = getattr(circuit, name)
        gate(*wires) if theta is None else gate(theta, *wires)
    state = Statevector.from_instruction(circuit).data
    if measured:
        classical = ClassicalRegister(width, "c")
        circuit.add_register(classical)
        circuit.measure(range(width), classical)
    return qasm3.dumps(circuit), state, {}


def native_cirq(width, gates):
    qubits = tuple(cirq.LineQubit.range(width))
    fixed = {"h": cirq.H, "x": cirq.X, "y": cirq.Y, "z": cirq.Z,
             "cx": cirq.CNOT, "swap": cirq.SWAP}
    rotations = {"rx": cirq.rx, "ry": cirq.ry, "rz": cirq.rz}
    operations = []
    for name, wires, theta in gates:
        gate = fixed[name] if theta is None else rotations[name](theta)
        operations.append(gate(*(qubits[wire] for wire in wires)))
    # Explicit one-operation moments retain source order. Explicit qubits
    # retain the physical register even when some wires are untouched.
    circuit = cirq.Circuit(cirq.Moment([op]) for op in operations)
    state = cirq.Simulator(dtype=np.complex128, split_untangled_states=False).simulate(circuit, qubit_order=qubits).final_state_vector
    source = str(cirq.QasmOutput(circuit.all_operations(), qubits, precision=17, version="3.0"))
    return source, state, {}


def native_pennylane(width, gates, measured):
    wires = tuple(range(width))
    fixed = {"h": qml.Hadamard, "x": qml.PauliX, "y": qml.PauliY, "z": qml.PauliZ,
             "cx": qml.CNOT, "swap": qml.SWAP}
    rotations = {"rx": qml.RX, "ry": qml.RY, "rz": qml.RZ}
    operations = [fixed[name](wires=targets) if theta is None else rotations[name](theta, wires=targets)
                  for name, targets, theta in gates]
    script = qml.tape.QuantumScript(operations, [qml.state()])
    device = qml.device("default.qubit", wires=wires, shots=None)
    state = np.asarray(qml.execute([script], device)[0])
    source2 = qml.to_openqasm(script, wires=wires, rotations=False, measure_all=measured, precision=17)

    # PennyLane writes QASM2 legacy qelib1 `swap`. Use the pinned Qiskit
    # parser's documented legacy instruction list, not a text rewrite.
    converted = qasm2.loads(source2, custom_instructions=qasm2.LEGACY_CUSTOM_INSTRUCTIONS)
    premeasurement = converted.remove_final_measurements(inplace=False) if measured else converted
    converted_state = Statevector.from_instruction(premeasurement).data
    # Qiskit wire 0 is LSB; PennyLane wire 0 is MSB for this device order.
    indices = [int(format(i, f"0{width}b")[::-1], 2) for i in range(1 << width)]
    error = phase_aligned_error(state, converted_state[indices])
    if error > 1.0e-12:
        raise RuntimeError(f"PennyLane QASM2 conversion amplitude mismatch: {error}")

    return qasm3.dumps(converted), state, {
        "source2": source2,
        "conversion_max_abs_error": error,
        "conversion": "qiskit.qasm2.loads(custom_instructions=qasm2.LEGACY_CUSTOM_INSTRUCTIONS) -> qiskit.qasm3.dumps",
    }


def phase_aligned_error(expected, actual):
    overlap = np.vdot(expected, actual)
    if not np.isfinite(overlap) or abs(overlap) < 1.0e-12:
        raise RuntimeError("cannot align invalid or orthogonal states")
    aligned = actual * np.conj(overlap / abs(overlap))
    return float(np.max(np.abs(aligned - expected)))


def write_raw(output, filename, source):
    data = source.encode("utf-8")
    (output / filename).write_bytes(data)
    return hashlib.sha256(data).hexdigest()


def emit_case(output, framework, case_id, width, gates, seed=None, measured=False):
    if framework == "qiskit":
        raw, state, extra = native_qiskit(width, gates, measured)
        source_order = "lsb_wire0"
        reference = "qiskit.quantum_info.Statevector.from_instruction (before measurement)"
        exporter = "qiskit.qasm3.dumps"
    elif framework == "cirq":
        if measured:
            raise ValueError("the measured corpus cases use Qiskit or PennyLane")
        raw, state, extra = native_cirq(width, gates)
        source_order = "msb_wire0"
        reference = "cirq.Simulator(dtype=numpy.complex128, split_untangled_states=False).simulate with explicit qubit_order"
        exporter = "cirq.QasmOutput(version=3.0, precision=17, explicit qubits)"
    else:
        raw, state, extra = native_pennylane(width, gates, measured)
        source_order = "msb_wire0"
        reference = "pennylane default.qubit, qml.execute QuantumScript with state measurement, explicit device wires"
        exporter = "pennylane.to_openqasm (native QASM2) -> pinned Qiskit QASM2 loader and QASM3 exporter"

    state = np.asarray(state)
    if state.dtype != np.complex128 or state.shape != (1 << width,):
        raise RuntimeError(f"unexpected native state dtype/shape {state.dtype}/{state.shape}")
    norm = float(np.linalg.norm(state))
    if not np.all(np.isfinite(state)) or abs(norm - 1.0) > 1.0e-12:
        raise RuntimeError(f"invalid native reference state for {case_id}: norm {norm}")
    if not raw.startswith("OPENQASM 3.0;"):
        raise RuntimeError(f"expected raw OpenQASM 3.0 for {case_id}")
    filename = f"{case_id}.qasm"
    entry = {
        "id": case_id,
        "framework": framework,
        "seed": seed,
        "qubits": width,
        "qasm3": filename,
        "sha256": write_raw(output, filename, raw),
        "source_order": source_order,
        "state": [[float(value.real), float(value.imag)] for value in state],
        "terminal_measurement": measured,
        "native_state_dtype": "complex128",
        "native_reference": reference,
        "exporter": exporter,
        "wire_order": list(range(width)),
    }
    if "source2" in extra:
        filename2 = f"{case_id}.qasm2"
        entry["qasm2"] = filename2
        entry["qasm2_sha256"] = write_raw(output, filename2, extra["source2"])
        entry["conversion_max_abs_error"] = extra["conversion_max_abs_error"]
        entry["conversion"] = extra["conversion"]
    return entry


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--requirements", type=Path, default=Path(__file__).with_name("requirements-python-alternatives.txt"))
    parser.add_argument("--output", type=Path,
                        default=Path(__file__).resolve().parent.parent / "test/fixtures/open_qasm3")
    args = parser.parse_args()
    versions, pinned = verify_pins(args.requirements)
    args.output.mkdir(parents=True, exist_ok=True)
    cases = []
    for framework in FRAMEWORKS:
        for seed in SEEDS:
            for width in WIDTHS:
                case_id = f"{framework}_seed{seed}_q{width}"
                cases.append(emit_case(args.output, framework, case_id, width, seeded_gates(seed, width), seed))
        cases.append(emit_case(args.output, framework, f"{framework}_asymmetric_q3", 3, ASYMMETRIC))
        cases.append(emit_case(args.output, framework, f"{framework}_wire0_x_q3", 3, [("x", (0,), None)]))
        if framework in ("qiskit", "pennylane"):
            cases.append(emit_case(args.output, framework, f"{framework}_terminal_measurement_q3", 3, ASYMMETRIC,
                                   measured=True))
    manifest = {"versions": versions, "requirements": pinned, "cases": cases}
    (args.output / "manifest.json").write_text(json.dumps(manifest, indent=2, sort_keys=True, allow_nan=False) + "\n",
                                               encoding="utf-8")
    conversions = [case["conversion_max_abs_error"] for case in cases if "conversion_max_abs_error" in case]
    print(f"Generated {len(cases)} cases, {len(conversions)} PennyLane conversions; maximum conversion error {max(conversions):.17g}")


if __name__ == "__main__":
    main()
