defmodule NxQuantum.Research.CliffordPower do
  @moduledoc false
  import Bitwise

  alias NxQuantum.GateOperation

  # i^p X^x Z^z; phases are exact modulo 4.
  def term({x, z, p}) do
    %{x_mask: x, z_mask: z, coeff: elem({{1.0, 0.0}, {0.0, 1.0}, {-1.0, 0.0}, {0.0, -1.0}}, p)}
  end

  def naive(ops, pauli, repetitions) when is_integer(repetitions) and repetitions >= 0 do
    reversed = Enum.reverse(ops)
    Enum.reduce(1..repetitions//1, pauli, fn _, current -> conjugate(reversed, current) end)
  end

  def power(ops, qubits, {x, z, p} = pauli, repetitions)
      when is_integer(qubits) and qubits > 0 and is_integer(repetitions) and repetitions >= 0 and x >= 0 and
             x < 1 <<< qubits and z >= 0 and z < 1 <<< qubits and p in 0..3 do
    reversed = Enum.reverse(ops)

    map =
      for wire <- 0..(qubits - 1), kind <- [:x, :z] do
        seed = if kind == :x, do: {1 <<< wire, 0, 0}, else: {0, 1 <<< wire, 0}
        conjugate(reversed, seed)
      end

    exponentiate(List.to_tuple(map), pauli, repetitions)
  end

  def power(_, _, _, _), do: raise(ArgumentError, "invalid Clifford power input")

  defp exponentiate(_map, pauli, 0), do: pauli

  defp exponentiate(map, pauli, r) do
    next = if (r &&& 1) == 1, do: apply_map(map, pauli), else: pauli

    if r == 1 do
      next
    else
      squared = map |> Tuple.to_list() |> Enum.map(&apply_map(map, &1)) |> List.to_tuple()
      exponentiate(squared, next, r >>> 1)
    end
  end

  # The X generators must precede Z generators to preserve canonical ordering.
  defp apply_map(map, {x, z, p}) do
    {0, 0, p}
    |> multiply_generators(map, x, 0, 0)
    |> multiply_generators(map, z, 1, 0)
  end

  defp multiply_generators(acc, _map, 0, _offset, _wire), do: acc

  defp multiply_generators(acc, map, mask, offset, wire) do
    next = if (mask &&& 1) == 1, do: multiply(acc, elem(map, 2 * wire + offset)), else: acc
    multiply_generators(next, map, mask >>> 1, offset, wire + 1)
  end

  defp multiply({x, z, p}, {a, b, q}) do
    {bxor(x, a), bxor(z, b), rem(p + q + 2 * parity(z &&& a), 4)}
  end

  defp parity(0), do: 0
  defp parity(n), do: bxor(1, parity(n &&& n - 1))
  defp bit(mask, wire), do: mask >>> wire &&& 1

  defp conjugate(reversed, pauli), do: Enum.reduce(reversed, pauli, &gate/2)

  defp gate(%GateOperation{name: :h, wires: [w]}, {x, z, p}) do
    a = bit(x, w)
    b = bit(z, w)
    toggle = bxor(a, b) <<< w
    {bxor(x, toggle), bxor(z, toggle), rem(p + 2 * a * b, 4)}
  end

  defp gate(%GateOperation{name: name, wires: [w]}, {x, z, p}) when name in [:x, :y, :z] do
    sign =
      case name do
        :x -> bit(z, w)
        :z -> bit(x, w)
        :y -> bxor(bit(x, w), bit(z, w))
      end

    {x, z, rem(p + 2 * sign, 4)}
  end

  defp gate(%GateOperation{name: :cnot, wires: [c, t]}, {x, z, p}) do
    {bxor(x, bit(x, c) <<< t), bxor(z, bit(z, t) <<< c), p}
  end

  defp gate(operation, _), do: raise(ArgumentError, "unsupported Clifford gate: #{inspect(operation)}")
end
