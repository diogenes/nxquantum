for file <- ["repeated_block.exs", "clifford_power.exs", "krylov_trajectory.exs"], do: Code.require_file(file, __DIR__)

defmodule LoopedMeasurements do
  @moduledoc false
  alias NxQuantum.Adapters.Simulators.StateVector.State
  alias NxQuantum.GateOperation, as: Gate
  alias NxQuantum.Research.CliffordPower
  alias NxQuantum.Research.KrylovTrajectory
  alias NxQuantum.Research.RepeatedBlock

  def run do
    compiler = if System.get_env("LOOPED_COMPILER") == "exla", do: EXLA, else: Nx.Defn.Evaluator

    IO.puts(
      "elixir=#{System.version()} otp=#{System.otp_release()} nx=#{Application.spec(:nx, :vsn)} compiler=#{inspect(compiler)} schedulers=#{System.schedulers_online()} samples=5"
    )

    Enum.each([2, 6], fn n ->
      ops = [Gate.new(:ry, [0], theta: 0.19), Gate.new(:cnot, [0, 1]), Gate.new(:rz, [1], theta: 0.31)]
      psi = State.initial_state(n)
      plan = RepeatedBlock.plan(ops, n)

      Enum.each([1, 10, 100, 1000], fn r ->
        expanded = fn -> State.apply_operations(psi, ops |> List.duplicate(r) |> List.flatten()) end
        host = fn -> Enum.reduce(1..r, psi, fn _, s -> State.apply_operations(s, ops) end) end
        loop = fn -> RepeatedBlock.run(psi, plan, r, compiler: compiler) end
        {cold_exp, a} = timed(expanded)
        {cold_loop, b} = timed(loop)
        error = a |> Nx.subtract(b) |> Nx.abs() |> Nx.reduce_max() |> Nx.to_number()
        norm_error = abs(1.0 - Nx.to_number(Nx.sum(State.probabilities(b))))
        if !(error <= 2.0e-5), do: raise("state mismatch: #{error}")

        IO.puts(
          "repeat,n=#{n},r=#{r},expanded_us=#{median(expanded)},host_us=#{median(host)},loop_us=#{median(loop)},first_expanded_us=#{cold_exp},first_loop_us=#{cold_loop},expanded_ops=#{length(ops) * r},compact_ops=#{length(ops)},max_error=#{error},norm_error=#{norm_error}"
        )
      end)
    end)

    Enum.each([8, 32, 64], fn n ->
      ops = Enum.flat_map(0..(n - 2), fn w -> [Gate.new(:h, [w]), Gate.new(:cnot, [w, w + 1]), Gate.new(:z, [w + 1])] end)
      p = {1, 1, 1}

      Enum.each([10, 100, 1000], fn r ->
        a = fn -> CliffordPower.naive(ops, p, r) end
        b = fn -> CliffordPower.power(ops, n, p, r) end
        if a.() != b.(), do: raise("Clifford mismatch")
        IO.puts("clifford,n=#{n},r=#{r},gate_count=#{length(ops)},naive_us=#{median(a)},power_us=#{median(b)}")
      end)
    end)

    Enum.each([4, 8], fn n ->
      ops = [Gate.new(:ry, [0], theta: 0.19), Gate.new(:cnot, [0, 1]), Gate.new(:rz, [1], theta: 0.31)]
      psi = State.initial_state(n)
      read = fn s -> State.expectation_pauli_z(s, 0, n) end

      Enum.each([4, 16, 32], fn k ->
        a = fn -> KrylovTrajectory.independent(psi, ops, k, read) end
        b = fn -> KrylovTrajectory.stream(psi, ops, k, read) end
        error = a.() |> Enum.zip(b.()) |> Enum.map(fn {x, y} -> abs(Nx.to_number(x) - Nx.to_number(y)) end) |> Enum.max()
        if !(error <= 2.0e-6), do: raise("trajectory mismatch")

        IO.puts(
          "krylov,n=#{n},k=#{k},independent_us=#{median(a)},stream_us=#{median(b)},independent_applications=#{div(k * (k + 1), 2)},stream_applications=#{k},max_error=#{error}"
        )
      end)
    end)
  end

  defp timed(fun) do
    :timer.tc(fn ->
      value = fun.()
      if match?(%Nx.Tensor{}, value), do: Nx.to_binary(value)
      value
    end)
  end

  defp median(fun) do
    _ = timed(fun)
    times = for _ <- 1..5, do: elem(timed(fun), 0)
    times |> Enum.sort() |> Enum.at(2)
  end
end

LoopedMeasurements.run()
