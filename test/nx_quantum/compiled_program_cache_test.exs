defmodule NxQuantum.CompiledProgramCacheTest do
  use ExUnit.Case, async: false

  alias NxQuantum.Adapters.Simulators.StateVector.CompiledProgramCache
  alias NxQuantum.Performance.EtsHeir

  setup do
    CompiledProgramCache.reset()
    on_exit(&CompiledProgramCache.reset/0)
    :ok
  end

  test "reuses one builder result and evicts at the fixed entry bound" do
    counter = :counters.new(1, [])

    build = fn ->
      :counters.add(counter, 1, 1)
      make_ref()
    end

    first = CompiledProgramCache.fetch(:a, build)
    assert CompiledProgramCache.fetch(:a, build) == first
    assert :counters.get(counter, 1) == 1
    for key <- 1..CompiledProgramCache.max_entries(), do: CompiledProgramCache.fetch(key, build)
    assert CompiledProgramCache.size() == CompiledProgramCache.max_entries()
    refute CompiledProgramCache.fetch(:a, build) == first
    assert CompiledProgramCache.size() == CompiledProgramCache.max_entries()
  end

  test "concurrent misses for one key compile once" do
    counter = :counters.new(1, [])

    results =
      1..12
      |> Task.async_stream(
        fn _ ->
          CompiledProgramCache.fetch(:same, fn ->
            :counters.add(counter, 1, 1)
            Process.sleep(20)
            make_ref()
          end)
        end,
        max_concurrency: 12
      )
      |> Enum.map(fn {:ok, result} -> result end)

    assert length(Enum.uniq(results)) == 1
    assert :counters.get(counter, 1) == 1
  end

  test "cached entry survives a caller exiting" do
    token = make_ref()
    assert fn -> CompiledProgramCache.fetch(:owner_lifetime, fn -> token end) end |> Task.async() |> Task.await() == token
    assert CompiledProgramCache.fetch(:owner_lifetime, fn -> :rebuilt end) == token
  end

  test "concurrent distinct inserts stay within the bound" do
    1..64
    |> Task.async_stream(fn key -> CompiledProgramCache.fetch(key, fn -> make_ref() end) end, max_concurrency: 32)
    |> Stream.run()

    assert CompiledProgramCache.size() == CompiledProgramCache.max_entries()
  end

  test "the cache heir keeps a table when its creating process exits" do
    parent = self()

    {pid, ref} =
      spawn_monitor(fn ->
        table = :ets.new(:program_cache_heir_test, EtsHeir.with_heir([:set, :public]))
        :ets.insert(table, {:key, :value})
        send(parent, {:table, table})

        receive do
          :done -> :ok
        end
      end)

    assert_receive {:table, table}
    send(pid, :done)
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}
    assert :ets.info(table, :owner) == EtsHeir.keeper()
    assert :ets.lookup(table, :key) == [{:key, :value}]
  end
end
