defmodule NxQuantum.Features.Steps.OpenQASM3InteropSteps do
  @moduledoc false
  @behaviour NxQuantum.Features.FeatureSteps

  import ExUnit.Assertions

  alias NxQuantum.Circuit
  alias NxQuantum.Estimator

  @impl true
  def feature, do: "open_qasm3_interop.feature"

  @impl true
  def execute(%{text: "a supported OpenQASM 3 rotation with terminal identity measurement"}, ctx) do
    Map.put(ctx, :qasm, """
    OPENQASM 3.0;
    include "stdgates.inc";
    qubit[1] q;
    bit[1] c;
    ry(pi/2) q[0];
    c = measure q;
    """)
  end

  def execute(%{text: "I import and execute the circuit in deterministic float64 mode"}, ctx) do
    assert {:ok, circuit} = Circuit.from_qasm(ctx.qasm)
    assert {:ok, value} = Estimator.expectation_result(circuit, observable: :pauli_x, wire: 0, precision: :f64)
    assert Nx.type(value) == {:f, 64}
    Map.merge(ctx, %{circuit: circuit, value: value})
  end

  def execute(%{text: "the Pauli X expectation is 1 within 1e-12"}, ctx) do
    assert_in_delta Nx.to_number(ctx.value), 1.0, 1.0e-12
    ctx
  end

  def execute(%{text: "exporting the imported circuit preserves full register terminal measurement"}, ctx) do
    assert {:ok, qasm} = Circuit.to_qasm(ctx.circuit)
    assert qasm =~ "bit[1] c;"
    assert qasm =~ "c = measure q;"
    ctx
  end

  def execute(%{text: "an OpenQASM 3 circuit with a gate after measurement"}, ctx) do
    Map.put(ctx, :qasm, """
    OPENQASM 3.0;
    include "stdgates.inc";
    qubit[1] q;
    bit[1] c;
    c = measure q;
    x q[0];
    """)
  end

  def execute(%{text: "I import the OpenQASM 3 circuit"}, ctx) do
    Map.put(ctx, :result, Circuit.from_qasm(ctx.qasm))
  end

  def execute(%{text: "the importer reports an unsupported measurement at line 6"}, ctx) do
    assert {:error, %{code: :unsupported_qasm_construct, construct: :measurement, line: 6}} = ctx.result
    ctx
  end
end
