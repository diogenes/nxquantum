defmodule NxQuantum.Performance.EtsHeirTest do
  # Regression test for the KG-20 follow-up. An ETS table is deleted when its owner exits. The
  # control test shows the defect exists without the heir option; the positive test shows that
  # with it, the table and its entries survive their creator. Process exits are awaited with a
  # monitor, and the table check is bounded (no sleeps-as-timing, no random data).
  use ExUnit.Case, async: true

  alias NxQuantum.Performance.EtsHeir

  test "a named table created with the heir option survives the process that created it" do
    name = :"nxq_ets_heir_positive_#{System.unique_integer([:positive])}"

    creator =
      spawn(fn ->
        :ets.new(name, EtsHeir.with_heir([:named_table, :set, :public]))
        :ets.insert(name, {:entry, 42})
      end)

    await_exit(creator)

    assert eventually(fn -> :ets.whereis(name) != :undefined end)
    assert :ets.lookup(name, :entry) == [{:entry, 42}]
  end

  test "without the heir option the table is deleted with the process that created it (control)" do
    name = :"nxq_ets_heir_control_#{System.unique_integer([:positive])}"

    creator =
      spawn(fn ->
        :ets.new(name, [:named_table, :set, :public])
        :ets.insert(name, {:entry, 42})
      end)

    await_exit(creator)

    assert eventually(fn -> :ets.whereis(name) == :undefined end)
  end

  test "with_heir/1 returns the options unchanged apart from one heir entry" do
    options = [:named_table, :set, :public]

    assert [{:heir, keeper, nil} | ^options] = EtsHeir.with_heir(options)
    assert is_pid(keeper)
    assert Process.alive?(keeper)
    assert EtsHeir.keeper() == keeper
  end

  defp await_exit(pid) do
    ref = Process.monitor(pid)
    assert_receive {:DOWN, ^ref, :process, ^pid, _reason}
  end

  # Bounded polling: at most 200 checks, 1 ms apart. The ETS transfer happens during the
  # owner's exit, so this only covers scheduling of the cleanup, not a timing claim.
  defp eventually(fun, attempts \\ 200)
  defp eventually(_fun, 0), do: false

  defp eventually(fun, attempts) do
    if fun.() do
      true
    else
      Process.sleep(1)
      eventually(fun, attempts - 1)
    end
  end
end
