defmodule NxQuantum.Interop.OpenQASM3ImportTest do
  use ExUnit.Case, async: true

  alias NxQuantum.Circuit
  alias NxQuantum.GateOperation
  alias NxQuantum.Interop.OpenQASM3

  describe "from_qasm/2 golden input" do
    test "imports the Bell circuit" do
      text = """
      OPENQASM 3.0;
      include "stdgates.inc";
      qubit[2] q;
      h q[0];
      cx q[0], q[1];
      """

      assert {:ok, circuit} = Circuit.from_qasm(text)
      assert circuit.qubits == 2
      assert Enum.map(circuit.operations, &{&1.name, &1.wires}) == [{:h, [0]}, {:cnot, [0, 1]}]
    end

    test "imports rotation angles as floats, with comments and blank lines" do
      text = """
      OPENQASM 3;
      include "stdgates.inc";

      // one register, two rotations
      qubit[1] q;
      rx(0.5) q[0]; // inline comment
      ry(1.) q[0];
      rz(.25) q[0];
      rx(1e-3) q[0];
      """

      assert {:ok, circuit} = Circuit.from_qasm(text)

      assert Enum.map(circuit.operations, &{&1.name, &1.params}) == [
               {:rx, %{theta: 0.5}},
               {:ry, %{theta: 1.0}},
               {:rz, %{theta: 0.25}},
               {:rx, %{theta: 1.0e-3}}
             ]
    end

    test "imports swap and the single-qubit Paulis" do
      text = """
      OPENQASM 3.0;
      include "stdgates.inc";
      qubit[2] q;
      x q[0];
      y q[1];
      z q[0];
      swap q[0], q[1];
      """

      assert {:ok, circuit} = Circuit.from_qasm(text)
      assert Enum.map(circuit.operations, & &1.name) == [:x, :y, :z, :swap]
    end

    test "the export of a swap circuit imports back to the same gate" do
      circuit =
        [qubits: 2]
        |> Circuit.new()
        |> Circuit.add_gate(GateOperation.new(:swap, [0, 1]))

      assert {:ok, qasm} = OpenQASM3.to_qasm(circuit)
      assert {:ok, imported} = Circuit.from_qasm(qasm)
      assert Enum.map(imported.operations, &{&1.name, &1.wires}) == [{:swap, [0, 1]}]
    end
  end

  describe "from_qasm/2 typed errors" do
    test "rejects input that has no header" do
      assert {:error, %{code: :invalid_qasm, reason: :missing_header, line: 1}} =
               Circuit.from_qasm("qubit[1] q;\nh q[0];\n")
    end

    test "rejects an unsupported OpenQASM version" do
      assert {:error, %{code: :invalid_qasm, reason: :missing_header}} =
               Circuit.from_qasm("OPENQASM 2.0;\nqubit[1] q;\n")
    end

    test "rejects a gate before any qubit register" do
      assert {:error, %{code: :invalid_qasm, reason: :missing_qubit_declaration, line: 3}} =
               Circuit.from_qasm("OPENQASM 3.0;\ninclude \"stdgates.inc\";\nh q[0];\n")
    end

    test "rejects a statement without a semicolon" do
      assert {:error, %{code: :invalid_qasm, reason: :missing_semicolon, line: 3}} =
               Circuit.from_qasm("OPENQASM 3.0;\nqubit[1] q;\nh q[0]\n")
    end

    test "rejects a zero-qubit register" do
      assert {:error, %{code: :invalid_qasm, reason: :invalid_qubit_count}} =
               Circuit.from_qasm("OPENQASM 3.0;\nqubit[0] q;\n")
    end

    test "rejects a gate on a wire outside the register" do
      assert {:error, %{code: :invalid_qasm, reason: :wire_out_of_range, line: 3}} =
               Circuit.from_qasm("OPENQASM 3.0;\nqubit[1] q;\nh q[1];\n")
    end

    test "rejects a two-qubit gate on the same wire twice" do
      assert {:error, %{code: :invalid_qasm, reason: :repeated_wire}} =
               Circuit.from_qasm("OPENQASM 3.0;\nqubit[2] q;\ncx q[1], q[1];\n")
    end

    test "rejects a malformed gate instead of guessing" do
      assert {:error, %{code: :invalid_qasm, reason: :malformed_gate}} =
               Circuit.from_qasm("OPENQASM 3.0;\nqubit[2] q;\nh q[0] q[1];\n")
    end

    test "names an unknown gate" do
      assert {:error,
              %{
                code: :unsupported_qasm_construct,
                construct: :gate,
                gate: "ccx",
                line: 3,
                statement: "ccx q[0], q[1], q[2];"
              }} = Circuit.from_qasm("OPENQASM 3.0;\nqubit[3] q;\nccx q[0], q[1], q[2];\n")
    end

    test "names a symbolic angle instead of evaluating it" do
      assert {:error,
              %{
                code: :unsupported_qasm_construct,
                construct: :unsupported_parameter,
                gate: "rx",
                text: "pi/2"
              }} = Circuit.from_qasm("OPENQASM 3.0;\nqubit[1] q;\nrx(pi/2) q[0];\n")
    end

    test "names a register that is not called q" do
      assert {:error, %{code: :unsupported_qasm_construct, construct: :register_name, name: "r"}} =
               Circuit.from_qasm("OPENQASM 3.0;\nqubit[1] r;\n")
    end

    test "names a second register" do
      assert {:error, %{code: :unsupported_qasm_construct, construct: :multiple_registers}} =
               Circuit.from_qasm("OPENQASM 3.0;\nqubit[1] q;\nqubit[1] r;\n")
    end

    test "names an include other than stdgates.inc" do
      assert {:error, %{code: :unsupported_qasm_construct, construct: :include, path: "other.inc"}} =
               Circuit.from_qasm("OPENQASM 3.0;\ninclude \"other.inc\";\nqubit[1] q;\n")
    end

    test "names a measurement rather than dropping it" do
      assert {:error, %{code: :unsupported_qasm_construct, construct: :measurement, line: 4}} =
               Circuit.from_qasm("OPENQASM 3.0;\nqubit[1] q;\nh q[0];\nc = measure q;\n")
    end

    test "names classical bits, so an export with measure: true is reported" do
      circuit = [qubits: 1] |> Circuit.new() |> Circuit.add_gate(GateOperation.new(:h, [0]))

      assert {:ok, qasm} = OpenQASM3.to_qasm(circuit, measure: true)

      assert {:error, %{code: :unsupported_qasm_construct, construct: :classical_bits}} =
               Circuit.from_qasm(qasm)
    end
  end
end
