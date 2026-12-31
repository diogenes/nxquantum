defmodule NxQuantum.Bench.H24CompiledF64 do
  @moduledoc false
  alias NxQuantum.Adapters.Simulators.StateVector
  alias NxQuantum.Circuit
  alias NxQuantum.GateOperation

  def run do
    IO.puts(
      "H2.4 f64: synchronized deterministic observable batch; explicit portable vs selected EXLA host; evolved-state cache bypassed"
    )

    IO.puts("First EXLA call occurs after portable setup, not an isolated fresh-process comparison")
    Enum.each([{4, 5}, {8, 30}, {12, 30}], &measure/1)
  end

  defp circuit(qubits, pairs, offset) do
    Enum.reduce(0..(pairs - 1), Circuit.new(qubits: qubits), fn i, acc ->
      acc
      |> Circuit.add_gate(GateOperation.new(:ry, [rem(i, qubits)], theta: i / 13 + offset))
      |> Circuit.add_gate(GateOperation.new(:cnot, [rem(i, qubits), rem(i + 1, qubits)]))
    end)
  end

  defp run_batch(circuit, profile) do
    specs = [%{observable: :pauli_z, wire: 0}, %{observable: :pauli_x, wire: circuit.qubits - 1}]
    StateVector.expectations(circuit, specs, precision: :f64, runtime_profile: profile, cache_evolved_state: false)
  end

  defp timed(fun) do
    {us, result} = :timer.tc(fn -> Nx.to_binary(fun.()) end)
    {us, result}
  end

  defp median(samples), do: samples |> Enum.sort() |> Enum.at(div(length(samples), 2))

  defp measure({q, pairs}) do
    input = circuit(q, pairs, 0)
    {portable_first, _} = timed(fn -> run_batch(input, :cpu_portable) end)
    {compiled_first, _} = timed(fn -> run_batch(input, :cpu_compiled) end)
    portable = for _ <- 1..7, do: elem(timed(fn -> run_batch(input, :cpu_portable) end), 0)
    compiled = for _ <- 1..7, do: elem(timed(fn -> run_batch(input, :cpu_compiled) end), 0)
    varied = for i <- 1..7, do: elem(timed(fn -> run_batch(circuit(q, pairs, i / 100), :cpu_compiled) end), 0)

    error =
      Nx.to_number(
        Nx.reduce_max(
          Nx.abs(
            Nx.subtract(
              Nx.backend_transfer(run_batch(input, :cpu_compiled), Nx.BinaryBackend),
              run_batch(input, :cpu_portable)
            )
          )
        )
      )

    IO.inspect(%{
      qubits: q,
      gates: 2 * pairs,
      first_portable_us: portable_first,
      first_compiled_after_portable_us: compiled_first,
      warm_portable_median_us: median(portable),
      warm_compiled_median_us: median(compiled),
      varied_compiled_median_us: median(varied),
      maximum_error: error
    })
  end
end

NxQuantum.Bench.H24CompiledF64.run()
