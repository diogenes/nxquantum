defmodule NxQuantum.Bench.H24CompiledEvolution do
  @moduledoc false

  alias NxQuantum.Adapters.Simulators.StateVector.CompiledEvolution
  alias NxQuantum.Adapters.Simulators.StateVector.State
  alias NxQuantum.Circuit
  alias NxQuantum.GateOperation

  def run do
    IO.puts("H2.4: CPU EXLA, same c64 circuit, results synchronized; evolved-state cache bypassed")
    IO.puts("Each compiled first-call follows the previous-path setup; it is not a fresh-process cold measurement")
    Enum.each([{4, 5}, {8, 30}, {12, 30}], fn {qubits, pairs} -> measure(qubits, pairs) end)
  end

  defp circuit(qubits, pairs, offset) do
    base = [qubits: qubits] |> Circuit.new() |> Circuit.add_gate(GateOperation.new(:rx, [0], theta: 0.3))

    Enum.reduce(0..(pairs - 1), base, fn i, acc ->
      acc
      |> Circuit.add_gate(GateOperation.new(:ry, [rem(i, qubits)], theta: i / 13 + offset))
      |> Circuit.add_gate(GateOperation.new(:cnot, [rem(i, qubits), rem(i + 1, qubits)]))
    end)
  end

  defp previous(circuit) do
    circuit.qubits
    |> State.initial_state()
    |> State.apply_operations(circuit.operations)
    |> Nx.backend_transfer({EXLA.Backend, client: :host})
  end

  defp compiled(circuit), do: CompiledEvolution.evolve(circuit, compiler: EXLA, client: :host)

  defp timed(fun) do
    {us, result} = :timer.tc(fn -> Nx.to_binary(fun.()) end)
    {us, result}
  end

  defp median(samples), do: samples |> Enum.sort() |> Enum.at(div(length(samples), 2))

  defp measure(qubits, pairs) do
    input = circuit(qubits, pairs, 0)
    {old_cold, _} = timed(fn -> previous(input) end)
    {new_cold, _} = timed(fn -> compiled(input) end)
    old = for _ <- 1..7, do: elem(timed(fn -> previous(input) end), 0)
    new = for _ <- 1..7, do: elem(timed(fn -> compiled(input) end), 0)

    varied =
      for i <- 1..7 do
        changed = circuit(qubits, pairs, i / 100)
        elem(timed(fn -> compiled(changed) end), 0)
      end

    error =
      input
      |> compiled()
      |> Nx.backend_transfer(Nx.BinaryBackend)
      |> Nx.subtract(input |> previous() |> Nx.backend_transfer(Nx.BinaryBackend))
      |> Nx.abs()
      |> Nx.reduce_max()
      |> Nx.to_number()

    IO.inspect(%{
      qubits: qubits,
      gates: 2 * pairs + 1,
      first_previous_us: old_cold,
      first_compiled_after_previous_setup_us: new_cold,
      warm_previous_median_us: median(old),
      warm_compiled_median_us: median(new),
      changed_parameters_median_us: median(varied),
      max_state_abs_difference: error
    })
  end
end

NxQuantum.Bench.H24CompiledEvolution.run()
