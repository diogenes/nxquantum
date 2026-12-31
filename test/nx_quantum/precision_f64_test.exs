defmodule NxQuantum.PrecisionF64Test do
  use ExUnit.Case, async: true

  alias NxQuantum.Adapters.Simulators.StateVector.Float64Path
  alias NxQuantum.Circuit
  alias NxQuantum.GateOperation

  @analytic_tolerance 1.0e-12
  @agreement_tolerance 1.0e-6

  defp add(circuit, name, wires, params \\ []), do: Circuit.add_gate(circuit, GateOperation.new(name, wires, params))

  describe "analytic references (precision: :f64)" do
    test "RY(theta) on |0> gives <Z> = cos(theta) to 1e-12" do
      for theta <- [0.0, 0.3, 1.1, :math.pi() / 2, 2.9] do
        circuit = [qubits: 1] |> Circuit.new() |> add(:ry, [0], theta: theta)
        value = Circuit.expectation(circuit, observable: :pauli_z, wire: 0, precision: :f64)

        assert Nx.type(value) == {:f, 64}
        assert abs(Nx.to_number(value) - :math.cos(theta)) < @analytic_tolerance
      end
    end

    test "the evolved state has norm 1 to 1e-12" do
      circuit =
        [qubits: 3]
        |> Circuit.new()
        |> add(:h, [0])
        |> add(:ry, [1], theta: 0.7)
        |> add(:cnot, [0, 2])
        |> add(:rz, [2], theta: 1.3)
        |> add(:rx, [1], theta: 0.4)

      norm = circuit |> Float64Path.evolve() |> Nx.abs() |> Nx.pow(2) |> Nx.sum() |> Nx.to_number()
      assert abs(norm - 1.0) < @analytic_tolerance
    end

    test "a Bell pair has <Z> = 0 on each wire to 1e-12" do
      circuit = [qubits: 2] |> Circuit.new() |> add(:h, [0]) |> add(:cnot, [0, 1])

      for wire <- [0, 1] do
        value = Circuit.expectation(circuit, observable: :pauli_z, wire: wire, precision: :f64)
        assert abs(Nx.to_number(value)) < @analytic_tolerance
      end
    end
  end

  describe "agreement with the f32 engine" do
    test "float64 and the default path agree to 1e-6 on a fixed circuit" do
      circuit =
        [qubits: 3]
        |> Circuit.new()
        |> add(:h, [0])
        |> add(:rx, [1], theta: 0.55)
        |> add(:cnot, [0, 1])
        |> add(:ry, [2], theta: 1.05)
        |> add(:rz, [0], theta: 0.25)
        |> add(:cnot, [2, 0])

      for observable <- [:pauli_x, :pauli_y, :pauli_z], wire <- [0, 1, 2] do
        f32 = Circuit.expectation(circuit, observable: observable, wire: wire)
        f64 = Circuit.expectation(circuit, observable: observable, wire: wire, precision: :f64)

        assert abs(Nx.to_number(Nx.as_type(f32, {:f, 64})) - Nx.to_number(f64)) < @agreement_tolerance
      end
    end
  end

  describe "precision isolation" do
    test "an f32 call does not change the result of an f64 call on the same circuit" do
      circuit = [qubits: 1] |> Circuit.new() |> add(:ry, [0], theta: 0.9)

      _f32 = Circuit.expectation(circuit, observable: :pauli_z, wire: 0)
      f64 = Circuit.expectation(circuit, observable: :pauli_z, wire: 0, precision: :f64)

      assert Nx.type(f64) == {:f, 64}
      assert abs(Nx.to_number(f64) - :math.cos(0.9)) < @analytic_tolerance
    end

    test "the default precision is f32" do
      circuit = [qubits: 1] |> Circuit.new() |> add(:ry, [0], theta: 0.9)
      assert Nx.type(Circuit.expectation(circuit, observable: :pauli_z, wire: 0)) == {:f, 32}
    end
  end

  describe "typed errors" do
    test "an unknown precision raises" do
      circuit = [qubits: 1] |> Circuit.new() |> add(:h, [0])

      assert_raise ArgumentError, ~r/precision must be :f32 or :f64/, fn ->
        Circuit.expectation(circuit, observable: :pauli_z, wire: 0, precision: :f16)
      end
    end

    test "a non-Pauli observable raises under :f64" do
      circuit = [qubits: 1] |> Circuit.new() |> add(:h, [0])

      assert_raise ArgumentError, ~r/supports the Pauli observables/, fn ->
        apply(Float64Path, :expectation, [circuit, :hamiltonian, 0])
      end
    end
  end
end
