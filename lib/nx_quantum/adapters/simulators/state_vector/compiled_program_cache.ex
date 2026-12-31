defmodule NxQuantum.Adapters.Simulators.StateVector.CompiledProgramCache do
  @moduledoc false

  # FIFO count bound, not a native-memory byte bound. Executables in active
  # callers can outlive eviction. Single-flight compilation uses a node-local lock.
  alias NxQuantum.Performance.EtsHeir

  @table :nxq_compiled_program_cache
  @max_entries 16

  @spec fetch(term(), (-> term())) :: term()
  def fetch(key, builder) when is_function(builder, 0) do
    :global.trans(
      {{__MODULE__, :cache}, self()},
      fn ->
        table = ensure_table()

        case :ets.lookup(table, key) do
          [{^key, result, _seq}] ->
            result

          [] ->
            result = builder.()
            if :ets.info(table, :size) >= @max_entries, do: evict_oldest(table)
            :ets.insert(table, {key, result, System.unique_integer([:positive, :monotonic])})
            result
        end
      end,
      [node()]
    )
  end

  @spec reset() :: :ok
  def reset do
    :global.trans(
      {{__MODULE__, :cache}, self()},
      fn ->
        :ets.delete_all_objects(ensure_table())
        :ok
      end,
      [node()]
    )
  end

  @spec size() :: non_neg_integer()
  def size do
    :global.trans({{__MODULE__, :cache}, self()}, fn -> :ets.info(ensure_table(), :size) end, [node()])
  end

  @spec max_entries() :: pos_integer()
  def max_entries, do: @max_entries

  defp ensure_table do
    case :ets.whereis(@table) do
      :undefined ->
        try do
          :ets.new(@table, EtsHeir.with_heir([:named_table, :set, :public, read_concurrency: true]))
        rescue
          ArgumentError -> @table
        end

      table ->
        table
    end
  end

  defp evict_oldest(table) do
    {key, _value, _sequence} = table |> :ets.tab2list() |> Enum.min_by(&elem(&1, 2))
    :ets.delete(table, key)
  end
end
