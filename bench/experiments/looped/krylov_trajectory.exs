defmodule NxQuantum.Research.KrylovTrajectory do
  @moduledoc false
  alias NxQuantum.Adapters.Simulators.StateVector.State

  def stream(initial, operations, max_power, read) when is_integer(max_power) and max_power >= 0 do
    {_, reversed} =
      Enum.reduce(1..max_power//1, {initial, [read.(initial)]}, fn _, {state, results} ->
        next = State.apply_operations(state, operations)
        {next, [read.(next) | results]}
      end)

    Enum.reverse(reversed)
  end

  def independent(initial, operations, max_power, read) when is_integer(max_power) and max_power >= 0 do
    Enum.map(0..max_power, fn power ->
      expanded = operations |> List.duplicate(power) |> List.flatten()
      initial |> State.apply_operations(expanded) |> read.()
    end)
  end
end
