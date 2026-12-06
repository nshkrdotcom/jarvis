defmodule Jarvis.Core.WorldTest do
  use ExUnit.Case, async: true
  alias Jarvis.{Command, Episode, Observation, Proposal}
  alias Jarvis.Core.{Policy, World}

  setup do
    {:ok, world} = World.new(sources: ["desktop"], projects: ["nook", "jarvis"], episode_limit: 2)
    {:ok, world} = World.connect(world, "desktop", "g1", 0)
    %{world: world}
  end

  defp obs(seq, kind, data, generation \\ "g1") do
    %Observation{
      source_id: "desktop",
      generation: generation,
      sequence: seq,
      kind: kind,
      data: data
    }
  end

  defp apply!(world, seq, kind, data, now) do
    {:ok, next} = World.ingest(world, obs(seq, kind, data), now)
    next
  end

  test "registered sessions produce deterministic bounded focus intervals", %{world: world} do
    events = [
      {1, :session, %{state: :active}, 10},
      {2, :workspace, %{project_id: "nook"}, 20},
      {3, :activity, %{engaged: true}, 30},
      {4, :workspace, %{project_id: "jarvis"}, 50},
      {5, :workspace, %{project_id: "nook"}, 60},
      {6, :session, %{state: :locked}, 70}
    ]

    replay = fn ->
      Enum.reduce(events, world, fn {seq, kind, data, now}, acc ->
        apply!(acc, seq, kind, data, now)
      end)
    end

    result = replay.()
    assert result == replay.()

    assert [
             %Episode{project_id: "nook", reason: :session_inactive} = first,
             %Episode{project_id: "jarvis"}
           ] = result.episodes

    assert Episode.duration_ms(first) == 10
    assert World.snapshot(result).sources["desktop"].project_id == nil
  end

  test "sequence gaps invalidate focus and require fresh active session", %{world: world} do
    world = apply!(world, 1, :session, %{state: :active}, 0)
    world = apply!(world, 2, :workspace, %{project_id: "nook"}, 10)
    world = apply!(world, 3, :activity, %{engaged: true}, 20)
    world = apply!(world, 6, :workspace, %{project_id: "jarvis"}, 100)
    snapshot = World.snapshot(world)
    assert snapshot.sources["desktop"].missing_observations == 2
    assert snapshot.sources["desktop"].session == :unknown
    assert snapshot.sources["desktop"].project_id == nil
    assert [%Episode{reason: :gap, ended_at_ms: 20}] = snapshot.episodes

    assert {:error, :stale_sequence} =
             World.ingest(world, obs(6, :activity, %{engaged: true}), 101)

    world = apply!(world, 7, :session, %{state: :active}, 102)
    world = apply!(world, 8, :workspace, %{project_id: "jarvis"}, 103)
    assert World.snapshot(world).sources["desktop"].project_id == "jarvis"
  end

  test "rejects extra fields, unregistered projects and stale generations", %{world: world} do
    assert {:error, :invalid_observation} =
             World.ingest(world, obs(1, :activity, %{engaged: true, text: "synthetic"}), 0)

    assert {:error, :invalid_observation} = World.ingest(world, obs(1, :keyboard, %{}), 0)

    assert {:error, :unknown_project} =
             World.ingest(world, obs(1, :workspace, %{project_id: "unknown"}), 0)

    assert {:error, :stale_generation} =
             World.ingest(world, obs(1, :session, %{state: :active}, "old"), 0)

    assert {:error, :invalid_observation} = World.ingest(world, %{kind: :session}, 0)
    assert World.snapshot(world).sources["desktop"].last_sequence == 0
  end

  test "locked sessions never admit focus as current", %{world: world} do
    world = apply!(world, 1, :session, %{state: :locked}, 0)
    world = apply!(world, 2, :workspace, %{project_id: "nook"}, 1)
    assert World.snapshot(world).sources["desktop"].project_id == nil
  end

  test "commands produce proposals but cannot authorize effects", %{world: world} do
    command = %Command{request_id: "req-1", kind: :propose_verification, project_id: "nook"}

    assert {:ok,
            %Proposal{
              capability_id: "project.verify",
              capability_version: 1,
              arguments: %{project_id: "nook"}
            } = proposal} = World.command(world, command)

    assert {:error, :effects_disabled} = Policy.effect(proposal)
    assert {:error, :disclosure_disabled} = Policy.disclosure(%{})
    assert {:error, :paused} = world |> World.pause(1) |> World.command(command)
  end

  test "validates bounded configuration" do
    assert {:error, :invalid_configuration} = World.new(sources: ["duplicate", "duplicate"])
    assert {:error, :invalid_configuration} = World.new(episode_limit: 257)
    assert {:error, :invalid_configuration} = World.new(projects: ["not a canonical id"])
  end
end
