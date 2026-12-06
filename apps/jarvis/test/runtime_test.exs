defmodule Jarvis.RuntimeTest do
  use ExUnit.Case, async: true
  alias Jarvis.{Command, Observation, Proposal}

  setup do
    server = start_supervised!({Jarvis, sources: ["desktop"], projects: ["nook"]})
    {:ok, generation} = Jarvis.connect_source(server, "desktop")
    %{server: server, generation: generation}
  end

  defp obs(generation, seq, kind, data) do
    %Observation{
      source_id: "desktop",
      generation: generation,
      sequence: seq,
      kind: kind,
      data: data
    }
  end

  test "host can ingest and query through the public API", %{server: server, generation: gen} do
    assert :ok = Jarvis.ingest(server, obs(gen, 1, :session, %{state: :active}))
    assert :ok = Jarvis.ingest(server, obs(gen, 2, :workspace, %{project_id: "nook"}))

    assert :ok = Jarvis.ingest(server, obs(gen, 3, :activity, %{engaged: true}))

    assert {:ok, %{focused_sources: ["desktop"]}} =
             Jarvis.command(server, %Command{
               request_id: "s1",
               kind: :project_status,
               project_id: "nook"
             })

    assert {:ok, %Proposal{}} =
             Jarvis.command(server, %Command{
               request_id: "p1",
               kind: :propose_verification,
               project_id: "nook"
             })

    assert {:error, :invalid_cognitive_request} = Jarvis.submit_cognition(server, %{})
  end

  test "pause invalidates generations; resume does not reopen sources", %{
    server: server,
    generation: gen
  } do
    assert :ok = Jarvis.ingest(server, obs(gen, 1, :session, %{state: :active}))
    assert :ok = Jarvis.ingest(server, obs(gen, 2, :workspace, %{project_id: "nook"}))
    assert :ok = Jarvis.pause(server)
    assert {:error, :paused} = Jarvis.ingest(server, obs(gen, 3, :activity, %{engaged: true}))
    assert {:error, :paused} = Jarvis.connect_source(server, "desktop")
    assert :ok = Jarvis.resume(server)

    assert {:error, :disconnected} =
             Jarvis.ingest(server, obs(gen, 3, :activity, %{engaged: true}))

    assert {:ok, new_gen} = Jarvis.connect_source(server, "desktop")
    refute gen == new_gen

    assert {:error, :stale_generation} =
             Jarvis.ingest(server, obs(gen, 3, :activity, %{engaged: true}))

    assert Jarvis.snapshot(server).sources["desktop"].project_id == nil
  end

  test "disconnect is generation-bound and cannot close a newer stream", %{
    server: server,
    generation: gen
  } do
    assert {:ok, next} = Jarvis.connect_source(server, "desktop")
    assert {:error, :stale_generation} = Jarvis.disconnect_source(server, "desktop", gen)
    assert :ok = Jarvis.disconnect_source(server, "desktop", next)
    refute Jarvis.snapshot(server).sources["desktop"].connected?
    assert {:error, :unknown_source} = Jarvis.connect_source(server, "unregistered")
  end

  test "separately supervised instances have separate state", %{server: server, generation: gen} do
    other =
      start_supervised!({Jarvis, id: :other_jarvis, sources: ["desktop"], projects: ["nook"]})

    assert :ok = Jarvis.ingest(server, obs(gen, 1, :session, %{state: :active}))
    assert Jarvis.snapshot(server).sources["desktop"].session == :active
    assert Jarvis.snapshot(other).sources["desktop"].session == :unknown
    refute Jarvis.snapshot(other).sources["desktop"].connected?
  end
end
