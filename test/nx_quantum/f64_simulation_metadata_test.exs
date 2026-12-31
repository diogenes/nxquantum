defmodule NxQuantum.F64SimulationMetadataTest do
  use ExUnit.Case, async: true

  alias NxQuantum.Adapters.Simulators.StateVector
  alias NxQuantum.Circuit
  alias NxQuantum.Estimator
  alias NxQuantum.GateOperation

  test "f64 reports the complex path actually executed for real-compatible gates" do
    Nx.with_default_backend(Nx.BinaryBackend, fn ->
      circuit = circuit()
      measured = %{circuit | measurement: %{observable: :pauli_z, wire: 0}}

      {value, facts} = StateVector.expectation_with_simulation(measured, precision: :f64)

      assert Nx.type(value) == {:f, 64}
      assert_in_delta Nx.to_number(value), :math.cos(0.3), 1.0e-12
      assert facts.evolution_path == :complex
      assert facts.state_backend == :portable
      assert facts.cache_status == :bypass

      assert {:ok, result} =
               Estimator.run(circuit, observables: [:pauli_z], wire: 0, precision: :f64, noise: [depolarizing: 0.1])

      assert result.metadata.simulation.evolution_path == :complex
    end)
  end

  test "f64 reports actual portable backend for a profile explicitly selecting BinaryBackend" do
    measured = %{circuit() | measurement: %{observable: :pauli_z, wire: 0}}

    Nx.with_default_backend(Nx.BinaryBackend, fn ->
      {_value, facts} =
        StateVector.expectation_with_simulation(measured,
          precision: :f64,
          runtime_profile: %{id: :cpu_compiled, backend: Nx.BinaryBackend}
        )

      assert facts.state_backend == :portable
    end)
  end

  if Code.ensure_loaded?(EXLA.Backend) do
    test "f64 reports the actual EXLA state backend under a process-local EXLA default" do
      assert {:ok, _started} = Application.ensure_all_started(:exla)
      measured = %{circuit() | measurement: %{observable: :pauli_z, wire: 0}}

      Nx.with_default_backend({EXLA.Backend, client: :host}, fn ->
        {value, facts} = StateVector.expectation_with_simulation(measured, precision: :f64)
        assert_in_delta Nx.to_number(value), :math.cos(0.3), 1.0e-12
        assert facts.evolution_path == :complex
        assert facts.state_backend == :compiled
      end)
    end
  end

  defp circuit do
    [qubits: 1]
    |> Circuit.new()
    |> Circuit.add_gate(GateOperation.new(:ry, [0], theta: 0.3))
  end
end
