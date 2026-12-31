defmodule NxQuantum.FusionSelectionTest do
  use ExUnit.Case, async: true

  alias NxQuantum.Adapters.Simulators.StateVector.Fusion
  alias NxQuantum.GateOperation

  defp op(name, wires, params \\ []), do: GateOperation.new(name, wires, params)

  defp dense_run(wires, count, offset \\ 0.0) do
    Enum.map(0..(count - 1), fn index ->
      wire = Enum.at(wires, rem(index, length(wires)))
      op(:rx, [wire], theta: offset + 0.01 * index)
    end)
  end

  defp diagonal_run(wires, count) do
    Enum.map(0..(count - 1), fn index ->
      wire = Enum.at(wires, rem(index, length(wires)))
      op(:rz, [wire], theta: 0.01 * index)
    end)
  end

  defp step_index({:single, _wire, index}), do: index
  defp step_index({:cnot, _control, _target, index}), do: index

  test "selection preserves the ordinary compiled path below measured width and depth" do
    assert Fusion.selected_plan([], 16) == :unfused
    assert Fusion.selected_plan(dense_run([0, 1, 13, 14], 72), 15) == :unfused
    assert Fusion.selected_plan(dense_run([0, 1, 14, 15], 63), 16) == :unfused
    assert {:fused, [%{steps: steps}]} = Fusion.selected_plan(dense_run([0, 1, 14, 15], 64), 16)
    assert length(steps) == 64

    split = dense_run([0, 1, 14, 15], 36) ++ diagonal_run([0, 1, 14, 15], 36)
    assert Fusion.selected_plan(split, 16) == :unfused
  end

  test "diagonal selection uses the stronger integrated evidence threshold" do
    assert Fusion.selected_plan(diagonal_run([0, 1, 14, 15], 79), 16) == :unfused
    assert Fusion.selected_plan(diagonal_run([0, 1, 15, 16], 64), 17) == :unfused
    assert {:fused, [%{kind: :diagonal, steps: steps}]} = Fusion.selected_plan(diagonal_run([0, 1, 14, 15], 80), 16)
    assert length(steps) == 80
    assert {:fused, [%{kind: :diagonal, steps: steps}]} = Fusion.selected_plan(diagonal_run([0, 1, 16, 17], 64), 18)
    assert length(steps) == 64
  end

  test "selection retains eligible dense and diagonal blocks while other gates stay direct and ordered" do
    wires = [0, 1, 14, 15]

    operations =
      [op(:h, [15]), op(:rz, [15], theta: 0.21)] ++
        dense_run(wires, 72) ++
        diagonal_run(wires, 80) ++
        [op(:x, [0]), op(:cnot, [15, 0])]

    assert {:fused, plan} = Fusion.selected_plan(operations, 16)
    assert Enum.map(plan, &length(&1.steps)) == [1, 1, 72, 80, 1, 1]
    assert Enum.map(plan, & &1.kind) == [:dense, :diagonal, :dense, :diagonal, :dense, :dense]

    assert Enum.flat_map(plan, fn block -> Enum.map(block.steps, &step_index/1) end) ==
             Enum.to_list(0..(length(operations) - 1))
  end

  test "selection does not extrapolate to unbounded local block depth" do
    wires = [0, 1, 14, 15]
    assert {:fused, [%{steps: steps}]} = Fusion.selected_plan(dense_run(wires, 96), 16)
    assert length(steps) == 96
    assert Fusion.selected_plan(dense_run(wires, 97), 16) == :unfused
    assert Fusion.selected_plan(dense_run(wires, 256), 16) == :unfused
    assert Fusion.selected_plan(diagonal_run(wires, 1000), 16) == :unfused

    operations = dense_run(wires, 256) ++ diagonal_run(wires, 80)
    assert {:fused, plan} = Fusion.selected_plan(operations, 16)
    assert Enum.all?(Enum.take(plan, 256), &(length(&1.steps) == 1))
    assert length(List.last(plan).steps) == 80
  end

  test "selected plan's topology ignores values, not static CNOT orientation" do
    wires = [0, 1, 14, 15]
    before = [op(:cnot, [15, 0])] ++ dense_run(wires, 71, 0.0)
    changed = [op(:cnot, [15, 0])] ++ dense_run(wires, 71, 0.2)
    reversed = [op(:cnot, [0, 15])] ++ dense_run(wires, 71, 0.0)

    assert {:fused, plan} = Fusion.selected_plan(before, 16)
    assert Fusion.selected_plan(changed, 16) == {:fused, plan}
    refute Fusion.selected_plan(reversed, 16) == {:fused, plan}
  end
end
