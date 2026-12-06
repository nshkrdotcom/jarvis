defmodule Jarvis.HostStreamTest do
  use ExUnit.Case, async: true
  alias Jarvis.Host.Stream

  test "full snapshots maintain one interval, close on idle and reject old bindings" do
    clock = start_supervised!({Agent, fn -> 1_700_000_000_000 end})
    read = fn -> Agent.get(clock, & &1) end

    server =
      start_supervised!(
        {Jarvis, sources: ["desktop"], projects: ["work"], clock: read, wall_clock: read}
      )

    assert {:ok, stream} = Stream.open(server, "desktop", "work")
    assert {:ok, first} = Stream.sample(stream, :active)
    Agent.update(clock, &(&1 + 1_000))
    assert {:ok, second} = Stream.sample(first, :active)
    Agent.update(clock, &(&1 + 1_000))
    assert {:ok, third} = Stream.sample(second, :idle)

    assert {:ok, [%{"duration_ms" => 2_000, "project_id" => "work"}]} =
             Jarvis.activity_history(server, "work")

    assert {:error, :stale_sequence} = Stream.sample(first, :active)
    assert :ok = Stream.close(third)
    assert {:ok, next} = Stream.open(server, "desktop", "work")
    assert {:error, :stale_generation} = Stream.sample(third, :active)
    assert {:ok, _} = Stream.sample(next, :active)
    assert {:error, :unknown_project} = Jarvis.activity_history(server, "other")
    assert {:error, :invalid_sample} = Stream.sample(next, %{key: "x"})
  end

  test "episode briefing requires an explicit configured local route" do
    server = start_supervised!({Jarvis, sources: ["desktop"], projects: ["work"]})
    assert {:error, :local_route_required} = Stream.brief(server, "work", nil, "brief-1")
    assert {:error, :local_route_required} = Stream.brief(server, "work", "remote", "brief-2")
  end
end
