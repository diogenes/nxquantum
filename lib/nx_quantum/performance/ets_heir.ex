defmodule NxQuantum.Performance.EtsHeir do
  @moduledoc """
  Keeps lazily created named ETS caches alive when the process that created them exits.

  An ETS table is deleted when its owner process exits. The state-vector and sampled-expectation
  caches create their tables on first use, in whichever process calls first. That process may be a
  short-lived test or request process, so its exit silently drops the cache (KG-20 follow-up).

  `with_heir/1` adds the `{:heir, pid, data}` option, which hands a table to a long-lived keeper
  process when its owner exits, so entries survive. The keeper is started once, unlinked, and
  ignores the `ETS-TRANSFER` messages it receives.
  """

  use GenServer

  @name __MODULE__

  @doc """
  Returns `options` with a heir option that names the long-lived keeper process.
  """
  @spec with_heir([term()]) :: [term()]
  def with_heir(options) when is_list(options) do
    [{:heir, keeper(), nil} | options]
  end

  @doc false
  @spec keeper() :: pid()
  def keeper do
    case Process.whereis(@name) do
      nil -> start_keeper()
      pid -> pid
    end
  end

  defp start_keeper do
    case GenServer.start(__MODULE__, :ok, name: @name) do
      {:ok, pid} -> pid
      {:error, {:already_started, pid}} -> pid
    end
  end

  @impl true
  def init(:ok), do: {:ok, nil}

  @impl true
  def handle_info(_message, state), do: {:noreply, state}
end
