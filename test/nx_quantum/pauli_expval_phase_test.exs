defmodule NxQuantum.PauliExpvalPhaseTest do
  use ExUnit.Case, async: true

  alias NxQuantum.Adapters.Simulators.StateVector.PauliExpval
  alias NxQuantum.Adapters.Simulators.StateVector.State
  alias NxQuantum.GateOperation
  alias NxQuantum.Observables.SparsePauli

  test "generic Pauli masks apply Z phase at the source index before X flips" do
    state =
      State.apply_operations(State.initial_state(2), [
        GateOperation.new(:ry, [0], theta: 0.44),
        GateOperation.new(:rx, [1], theta: 0.6)
      ])

    # I/X/Y/Z tensor pairs, including odd and even numbers of Y factors.
    single = [{0, 0, 0}, {1, 0, 0}, {1, 1, 1}, {0, 1, 0}]
    phases = {{1.0, 0.0}, {0.0, 1.0}, {-1.0, 0.0}, {0.0, -1.0}}

    for {x0, z0, p0} <- single, {x1, z1, p1} <- single do
      term = %{x_mask: x0 + 2 * x1, z_mask: z0 + 2 * z1, coeff: elem(phases, rem(p0 + p1, 4))}
      {:ok, sparse} = SparsePauli.new(2, [term])
      expected = State.expectation_from_state(state, SparsePauli.to_dense(sparse))
      actual = PauliExpval.expectation(state, term, 2)
      assert_in_delta Nx.to_number(actual), Nx.to_number(expected), 1.0e-6
    end
  end
end
