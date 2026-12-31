defmodule NxQuantum.Interop.OpenQASM3ImportTest do
  use ExUnit.Case, async: true

  alias NxQuantum.Circuit
  alias NxQuantum.Compiler
  alias NxQuantum.Estimator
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

      assert Enum.map(circuit.operations, &{&1.name, &1.wires}) == [
               {:x, [0]},
               {:y, [1]},
               {:z, [0]},
               {:cnot, [0, 1]},
               {:cnot, [1, 0]},
               {:cnot, [0, 1]}
             ]
    end

    test "the export of a swap circuit imports as runnable CNOTs with equivalent unitary" do
      alias NxQuantum.TestSupport.DenseReference

      circuit =
        [qubits: 2]
        |> Circuit.new()
        |> Circuit.add_gate(GateOperation.new(:swap, [0, 1]))

      assert {:ok, qasm} = OpenQASM3.to_qasm(circuit)
      assert {:ok, imported} = Circuit.from_qasm(qasm)
      assert qasm =~ "swap q[0], q[1];"

      assert Enum.map(imported.operations, &{&1.name, &1.wires}) == [
               {:cnot, [0, 1]},
               {:cnot, [1, 0]},
               {:cnot, [0, 1]}
             ]

      expected = DenseReference.unitary(2, circuit.operations)
      actual = DenseReference.unitary(2, imported.operations)
      assert DenseReference.distance_up_to_phase(actual, expected) < 1.0e-12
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
                text: "alpha/2"
              }} = Circuit.from_qasm("OPENQASM 3.0;\nqubit[1] q;\nrx(alpha/2) q[0];\n")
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

    test "names unused classical bits instead of silently dropping them" do
      assert {:error, %{code: :unsupported_qasm_construct, construct: :classical_bits, line: 3}} =
               Circuit.from_qasm("OPENQASM 3.0;\nqubit[1] q;\nbit[1] c;\n")
    end
  end

  describe "constant angle subset" do
    test "parses signed pi and finite numeric pi products or quotients in float64" do
      angles = [
        {"pi", :math.pi()},
        {"-pi", -:math.pi()},
        {" +pi ", :math.pi()},
        {"pi * -0.12345678901234567", :math.pi() * -0.12345678901234567},
        {"-0.25 * pi", -0.25 * :math.pi()},
        {"pi/2", :math.pi() / 2},
        {"-pi / -2e0", :math.pi() / 2},
        {"pi*1.2345678901234567e-4", :math.pi() * 1.2345678901234567e-4}
      ]

      for {source, expected} <- angles do
        assert {:ok, circuit} = Circuit.from_qasm("OPENQASM 3.0;\nqubit[1] q;\nrx(#{source}) q[0];\n")
        assert [%GateOperation{params: %{theta: theta}}] = circuit.operations
        assert is_float(theta)
        assert_in_delta theta, expected, 1.0e-15
      end
    end

    test "rejects general evaluation, malformed tokens, division by zero and nonfinite values" do
      for angle <- [
            "sin(pi)",
            "pi+pi",
            "pi/0",
            "pi/-0.0",
            "1e9999",
            "pi*1e308",
            "pi*pi",
            "p i",
            "1 2",
            "pi * 2 / 3",
            "System.cmd()",
            "NaN",
            "measure"
          ] do
        assert {:error, %{code: :unsupported_qasm_construct, construct: :unsupported_parameter, text: ^angle}} =
                 Circuit.from_qasm("OPENQASM 3.0;\nqubit[1] q;\nrx(#{angle}) q[0];\n")
      end
    end
  end

  describe "terminal computational basis measurement" do
    test "export with measure: true roundtrips and preserves intent by default" do
      circuit = [qubits: 2] |> Circuit.new() |> Circuit.add_gate(GateOperation.new(:h, [0]))
      assert {:ok, qasm} = Circuit.to_qasm(circuit, measure: true)
      assert {:ok, imported} = Circuit.from_qasm(qasm)
      assert imported.measurement == nil
      assert imported.metadata.qasm_measurement == :terminal_all
      assert imported.operations == circuit.operations
      assert {:ok, ^qasm} = Circuit.to_qasm(imported)
      assert {:ok, ^qasm} = Circuit.to_qasm(imported, measure: true)

      assert {:error, %{code: :unsupported_qasm_construct, construct: :measurement}} =
               Circuit.to_qasm(imported, measure: false)

      assert {:ok, value} = Estimator.expectation_result(imported, observable: :pauli_x, wire: 0, precision: :f64)
      assert Nx.type(value) == {:f, 64}
      assert_in_delta Nx.to_number(value), 1.0, 1.0e-12
    end

    test "accepts complete indexed identity measurement out of order and bit-before-qubit declarations" do
      text = "OPENQASM 3.0;\nbit[2] c;\nqubit[2] q;\nx q[1];\nc[1] = measure q[1];\nc[0] = measure q[0];\n"
      assert {:ok, imported} = Circuit.from_qasm(text)
      assert imported.metadata.qasm_measurement == :terminal_all
      assert {:ok, canonical} = Circuit.to_qasm(imported)
      assert canonical =~ "bit[2] c;\nx q[1];\nc = measure q;\n"
      assert {:ok, again} = Circuit.from_qasm(canonical)
      assert again.metadata.qasm_measurement == :terminal_all
    end

    test "metadata intent survives supported edits and optimization" do
      assert {:ok, circuit} = Circuit.from_qasm("OPENQASM 3.0;\nqubit[1] q;\nbit[1] c;\nc = measure q;\n")
      edited = circuit |> Circuit.bind(theta: 0.5) |> Circuit.add_gate(GateOperation.new(:x, [0]))
      {optimized, _} = Compiler.optimize(edited, passes: [:simplify])
      assert optimized.metadata.qasm_measurement == :terminal_all
      assert {:ok, qasm} = Circuit.to_qasm(optimized)
      assert qasm =~ "x q[0];\nc = measure q;\n"

      assert {:error, %{construct: :observable_measurement}} =
               Circuit.to_qasm(%{optimized | measurement: %{observable: :pauli_z, wire: 0}})
    end

    test "import options cannot manufacture measurement intent" do
      assert {:ok, circuit} =
               Circuit.from_qasm("OPENQASM 3.0;\nqubit[1] q;\n", qasm_measurement: :terminal_all, tag: :kept)

      refute Map.has_key?(circuit.metadata, :qasm_measurement)
      assert circuit.metadata.tag == :kept
      assert {:ok, qasm} = Circuit.to_qasm(circuit)
      refute qasm =~ "measure"
    end

    test "rejects unsupported measurement patterns and identifies the source" do
      prefix = "OPENQASM 3.0;\nqubit[2] q;\nbit[2] c;\n"

      for {statements, line} <- [
            {"c[0] = measure q[0];\n", 4},
            {"c[0] = measure q[1];\n", 4},
            {"c[2] = measure q[2];\n", 4},
            {"c[0] = measure q[0];\nc[0] = measure q[0];\n", 5},
            {"c[0] = measure q[0];\nc = measure q;\n", 5},
            {"c = measure q;\nc[0] = measure q[0];\n", 5},
            {"c = measure q;\nc = measure q;\n", 5},
            {"c[0] = measure q[0];\nx q[0];\nc[1] = measure q[1];\n", 5},
            {"c = measure q;\ninclude \"stdgates.inc\";\n", 5},
            {"c = measure q;\nbit[2] c;\n", 5},
            {"c = measure r;\n", 4},
            {"d[0] = measure q[0];\n", 4},
            {"measure q[0];\n", 4}
          ] do
        assert {:error, %{code: :unsupported_qasm_construct, construct: :measurement, line: ^line, statement: raw}} =
                 Circuit.from_qasm(prefix <> statements)

        assert is_binary(raw)
      end
    end

    test "rejects inappropriate bit register declarations" do
      for text <- [
            "qubit[2] q;\nbit[1] c;\nc = measure q;\n",
            "bit[1] c;\nqubit[2] q;\nc = measure q;\n",
            "qubit[2] q;\nbit[2] c;\nbit[2] d;\nc = measure q;\n",
            "qubit[2] q;\nbit[2] d;\n",
            "qubit[2] q;\nbit c;\n",
            "qubit[2] q;\nbit[0] c;\n",
            "qubit[2] q;\nx q[0];\nbit[2] c;\nc = measure q;\n"
          ] do
        assert {:error, %{code: :unsupported_qasm_construct, construct: :classical_bits, line: line, statement: raw}} =
                 Circuit.from_qasm("OPENQASM 3.0;\n" <> text)

        assert is_integer(line)
        assert is_binary(raw)
      end
    end
  end

  describe "unsupported control and custom constructs" do
    test "names control flow, reset and custom gates without requiring a trailing semicolon" do
      for {statement, construct} <- [
            {"if (true) {", :if},
            {"while (true) {", :while},
            {"for int i in [0:1] {", :for},
            {"gate custom a {", :gate_definition},
            {"def f() {", :def},
            {"reset q[0];", :reset},
            {"barrier q;", :barrier},
            {"input float theta;", :input}
          ] do
        assert {:error, %{code: :unsupported_qasm_construct, construct: ^construct, statement: ^statement, line: 3}} =
                 Circuit.from_qasm("OPENQASM 3.0;\nqubit[1] q;\n" <> statement <> "\n")
      end
    end
  end
end
