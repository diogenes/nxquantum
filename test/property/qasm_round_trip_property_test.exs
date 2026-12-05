defmodule NxQuantum.Property.QasmRoundTripPropertyTest do
  use ExUnit.Case, async: true

  alias NxQuantum.Circuit
  alias NxQuantum.TestSupport.DenseReference
  alias NxQuantum.TestSupport.RandomCircuits

  @seed_sets [{1, 2, 3}, {4, 5, 6}, {7, 8, 9}]
  @circuits_per_seed 12
  @max_qubits 6
  @max_depth 18
  @tolerance 1.0e-6

  test "to_qasm then from_qasm preserves the unitary up to global phase" do
    for seed <- @seed_sets, {{qubits, ops}, index} <- Enum.with_index(generate(seed)) do
      circuit = %Circuit{qubits: qubits, operations: ops}

      assert {:ok, qasm} = Circuit.to_qasm(circuit)
      assert {:ok, imported} = Circuit.from_qasm(qasm)
      assert imported.qubits == qubits

      expected = DenseReference.unitary(qubits, ops)
      actual = DenseReference.unitary(imported.qubits, imported.operations)
      distance = DenseReference.distance_up_to_phase(actual, expected)

      assert distance < @tolerance,
             "seed #{inspect(seed)} circuit #{index}: distance #{distance}"
    end
  end

  defp generate(seed) do
    {circuits, _state} =
      Enum.map_reduce(1..@circuits_per_seed, RandomCircuits.seeded(seed), fn _, state ->
        {qubits, state} = :rand.uniform_s(@max_qubits, state)
        {depth, state} = :rand.uniform_s(@max_depth, state)
        {ops, state} = RandomCircuits.operations(state, qubits, depth)
        {{qubits, ops}, state}
      end)

    circuits
  end
end
