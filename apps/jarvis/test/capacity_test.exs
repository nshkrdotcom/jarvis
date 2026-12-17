defmodule Jarvis.CapacityTest do
  use ExUnit.Case, async: true
  alias Jarvis.Capacity

  test "reservation death can be retried; issued death quarantines the physical model" do
    {:ok, capacity} = Capacity.start_link(self())

    first =
      spawn(fn ->
        receive do
          :stop -> :ok
        end
      end)

    assert :ok = Capacity.acquire(capacity, :model, first, "first", :interpret)
    Process.exit(first, :kill)
    assert_receive {:capacity_changed, ^capacity}
    assert %{model_busy: false, model_quarantined: false} = Capacity.status(capacity)

    second =
      spawn(fn ->
        receive do
          :stop -> :ok
        end
      end)

    assert :ok = Capacity.acquire(capacity, :model, second, "second", :interpret)
    assert :ok = Capacity.phase(capacity, :model, second, "second", :interpret, :issued)
    Process.exit(second, :kill)
    assert_receive {:capacity_changed, ^capacity}
    assert %{model_busy: false, model_quarantined: true} = Capacity.status(capacity)
    assert {:error, :busy} = Capacity.acquire(capacity, :model, self(), "third", :interpret)
    assert :ok = Capacity.acquire(capacity, :projection, self(), "projection", :project)
  end

  test "confirmed provider return permits a new execution" do
    {:ok, capacity} = Capacity.start_link(self())
    assert :ok = Capacity.acquire(capacity, :model, self(), "first", :interpret)
    assert :ok = Capacity.phase(capacity, :model, self(), "first", :interpret, :issued)
    assert :ok = Capacity.phase(capacity, :model, self(), "first", :interpret, :returned)
    assert :ok = Capacity.release(capacity, :model, self(), "first", :interpret)
    assert :ok = Capacity.acquire(capacity, :model, self(), "second", :interpret)
  end


end
