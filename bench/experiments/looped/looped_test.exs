ExUnit.start()

for file <- ["repeated_block.exs", "clifford_power.exs", "krylov_trajectory.exs"] do
  Code.require_file(file, __DIR__)
end

defmodule LoopedResearchTest do
  use ExUnit.Case

  alias NxQuantum.Adapters.Simulators.StateVector.PauliExpval
  alias NxQuantum.Adapters.Simulators.StateVector.State
  alias NxQuantum.GateOperation, as: Gate
  alias NxQuantum.Observables.SparsePauli
  alias NxQuantum.Research.CliffordPower
  alias NxQuantum.Research.KrylovTrajectory
  alias NxQuantum.Research.RepeatedBlock

  defp diff(a, b), do: a |> Nx.subtract(b) |> Nx.abs() |> Nx.reduce_max() |> Nx.to_number()
  defp state(n), do: State.initial_state(n)
  defp block, do: [Gate.new(:ry, [0], theta: 0.19), Gate.new(:cnot, [0, 1]), Gate.new(:rz, [1], theta: 0.31)]

  test "compact repeated evolution matches expanded state for zero and multiple iterations" do
    for n <- [2, 4], r <- [0, 1, 7, 30] do
      expected = State.apply_operations(state(n), block() |> List.duplicate(r) |> List.flatten())
      plan = RepeatedBlock.plan(block(), n)
      result = RepeatedBlock.run(state(n), plan, r)
      expanded = RepeatedBlock.run_expanded(state(n), plan, r)
      assert diff(result, expected) <= 2.0e-6
      assert diff(result, expanded) <= 2.0e-6
      assert_in_delta Nx.to_number(Nx.sum(State.probabilities(result))), 1.0, 2.0e-6
    end
  end

  test "analytic RY evolution and invalid repeat count" do
    ops = [Gate.new(:ry, [0], theta: 0.41)]
    result = RepeatedBlock.run(state(1), RepeatedBlock.plan(ops, 1), 9)
    assert_in_delta Nx.to_number(State.expectation_pauli_z(result, 0, 1)), :math.cos(9 * 0.41), 2.0e-6
    assert_raise ArgumentError, fn -> RepeatedBlock.run(state(1), RepeatedBlock.plan(ops, 1), -1) end
  end

  test "Clifford power preserves signed Pauli conjugation" do
    ops = [Gate.new(:h, [0]), Gate.new(:cnot, [0, 1]), Gate.new(:y, [1]), Gate.new(:z, [0])]

    for p <- [{0, 1, 0}, {1, 1, 1}, {3, 2, 1}], r <- [0, 1, 2, 7, 101] do
      assert CliffordPower.power(ops, 2, p, r) == CliffordPower.naive(ops, p, r)
    end

    assert CliffordPower.power([Gate.new(:h, [0])], 1, {1, 1, 1}, 1) == {1, 1, 3}
    assert_raise ArgumentError, fn -> CliffordPower.power([Gate.new(:rx, [0], theta: 0.1)], 1, {1, 0, 0}, 2) end
  end

  test "Clifford conjugated Pauli expectations match independent state evolution" do
    ops = [Gate.new(:h, [0]), Gate.new(:cnot, [0, 1]), Gate.new(:y, [1]), Gate.new(:h, [1])]
    psi = State.apply_operations(state(2), [Gate.new(:ry, [0], theta: 0.44), Gate.new(:rx, [1], theta: 0.6)])

    for r <- [0, 1, 2, 5, 9], {x, z, p} <- [{1, 0, 0}, {0, 2, 0}, {1, 1, 1}, {3, 3, 2}] do
      evolved = State.apply_operations(psi, ops |> List.duplicate(r) |> List.flatten())
      {:ok, sparse} = SparsePauli.new(2, [CliffordPower.term({x, z, p})])
      expected = State.expectation_from_state(evolved, SparsePauli.to_dense(sparse))
      actual = PauliExpval.expectation(psi, CliffordPower.term(CliffordPower.power(ops, 2, {x, z, p}, r)), 2)
      assert_in_delta Nx.to_number(actual), Nx.to_number(expected), 1.0e-6
    end
  end

  test "streamed Krylov trajectory agrees at every power" do
    psi = state(3)
    read = fn s -> State.expectation_pauli_z(s, 0, 3) end
    actual = KrylovTrajectory.stream(psi, block(), 12, read)
    expected = KrylovTrajectory.independent(psi, block(), 12, read)
    assert length(actual) == 13
    assert actual |> Enum.zip(expected) |> Enum.all?(fn {a, b} -> diff(a, b) <= 2.0e-6 end)
    assert KrylovTrajectory.stream(psi, block(), 0, read) == [read.(psi)]
  end
end
