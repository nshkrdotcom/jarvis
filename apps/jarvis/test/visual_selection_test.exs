defmodule Jarvis.VisualSelectionTest do
  use ExUnit.Case, async: true

  alias Jarvis.Core.WorldModel.VisualSelection
  alias Jarvis.Host.Stream
  alias Jarvis.Observation
  alias Jarvis.Store.SQLite

  @now 1_700_000_000_000
  @bytes <<137, 80, 78, 71, 13, 10, 26, 10, 1, 2, 3>>
  @descriptor %{
    "media_type" => "image/png",
    "sha256" => Base.encode16(:crypto.hash(:sha256, @bytes), case: :lower),
    "width" => 64,
    "height" => 48,
    "bytes" => byte_size(@bytes)
  }

  defp fixture do
    clock = start_supervised!({Agent, fn -> @now end})
    read = fn -> Agent.get(clock, & &1) end

    {clock,
     [
       sources: ["desktop"],
       projects: ["work", "other"],
       clock: read,
       wall_clock: read,
       source_ttl_ms: 60_000
     ]}
  end

  defp active(server) do
    {:ok, stream} = Stream.open(server, "desktop", "work")
    {:ok, stream} = Stream.sample(stream, :active)
    stream
  end

  defp prepare(stream, descriptor \\ @descriptor),
    do:
      Jarvis.prepare_visual_selection(
        stream.server,
        stream.source_id,
        stream.generation,
        stream.project_id,
        descriptor
      )

  defp confirm(stream, preview),
    do:
      Jarvis.confirm_visual_selection(
        stream.server,
        stream.source_id,
        preview["id"],
        preview["digest"]
      )

  test "descriptor binds exact bytes without admitting pixels, paths or unbounded dimensions" do
    assert :ok = VisualSelection.validate(@descriptor)
    assert VisualSelection.matches_image?(@descriptor, @bytes)
    refute VisualSelection.matches_image?(@descriptor, @bytes <> <<0>>)
    refute VisualSelection.matches_image?(@descriptor, <<0::88>>)

    for invalid <- [
          Map.put(@descriptor, "pixels", @bytes),
          Map.put(@descriptor, "path", "fixture.png"),
          Map.put(@descriptor, "sha256", "not-a-hash"),
          Map.put(@descriptor, "width", 2049),
          Map.put(@descriptor, "bytes", 2_097_153),
          Map.put(@descriptor, "media_type", "image/svg+xml"),
          @bytes
        ] do
      assert {:error, :invalid_visual_descriptor} = VisualSelection.validate(invalid)
    end
  end

  test "confirmation is one shot, inert, source scoped and leaves durable revision unchanged" do
    {_clock, opts} = fixture()
    server = start_supervised!({Jarvis, opts})
    stream = active(server)
    before = Jarvis.snapshot(server)

    assert {:error, :visual_source_not_current} =
             Jarvis.prepare_visual_selection(
               server,
               "desktop",
               stream.generation,
               "other",
               @descriptor
             )

    assert {:ok, first} = prepare(stream)
    assert first["dispatchable"] == false
    assert first["image"] == @descriptor
    assert first["purpose"] == "selected_visual_context"
    assert {:ok, second} = prepare(stream)
    refute first["id"] == second["id"]
    assert {:error, :invalid_visual_selection} = confirm(stream, first)

    assert {:error, :invalid_visual_selection} =
             confirm(stream, Map.put(second, "digest", "wrong"))

    assert {:ok, %{"status" => "selection_confirmed", "dispatchable" => false}} =
             confirm(stream, second)

    assert {:error, :invalid_visual_selection} = confirm(stream, second)
    assert Jarvis.snapshot(server).revision == before.revision
    assert Jarvis.snapshot(server).pending_jobs == 0
    assert {:ok, third} = prepare(stream)
    assert :ok = Jarvis.discard_visual_selection(server, "desktop", third["id"])
    assert {:error, :invalid_visual_selection} = confirm(stream, third)
  end

  test "unchanged samples preserve review; material changes, gaps, expiry and pause revoke it" do
    {clock, opts} = fixture()
    server = start_supervised!({Jarvis, opts})
    stream = active(server)
    assert {:ok, first} = prepare(stream)
    assert {:ok, stream} = Stream.sample(stream, :active)
    assert {:ok, _} = confirm(stream, first)

    assert {:ok, second} = prepare(stream)
    # A same-timestamp batch that leaves the final source looking identical
    # must nevertheless invalidate the earlier selection.
    batch =
      [:idle, :active]
      |> Enum.with_index(stream.sequence + 1)
      |> Enum.map(fn {status, sequence} ->
        %Observation{
          source_id: "desktop",
          generation: stream.generation,
          sequence: sequence,
          kind: :activity,
          data: %{engaged: status == :active}
        }
      end)

    assert :ok = Jarvis.ingest_batch(server, batch)
    stream = %{stream | sequence: stream.sequence + 2}
    assert {:error, :invalid_visual_selection} = confirm(stream, second)
    assert {:ok, gap_preview} = prepare(stream)

    assert :ok =
             Jarvis.ingest(server, %Observation{
               source_id: "desktop",
               generation: stream.generation,
               sequence: stream.sequence + 2,
               kind: :session,
               data: %{state: :active}
             })

    stream = %{stream | sequence: stream.sequence + 2}
    assert {:ok, stream} = Stream.sample(stream, :active)
    assert {:error, :invalid_visual_selection} = confirm(stream, gap_preview)

    assert {:ok, third} = prepare(stream)
    Agent.update(clock, &(&1 + 30_000))
    assert :ok = Jarvis.tick(server)
    assert {:error, :invalid_visual_selection} = confirm(stream, third)

    assert {:ok, task_preview} = prepare(stream)
    assert {:ok, _} = Jarvis.create_task(server, "work", "task", "Review fixture")
    assert {:ok, _} = Jarvis.select_task(server, "work", "task")
    assert {:error, :invalid_visual_selection} = confirm(stream, task_preview)
    assert {:ok, stream} = Stream.sample(stream, :active)
    assert {:ok, fourth} = prepare(stream)
    assert fourth["task_id"] == "task"
    assert :ok = Jarvis.pause(server)
    assert {:error, :paused} = confirm(stream, fourth)
    assert :ok = Jarvis.resume(server)
    fresh = active(server)
    assert {:error, :invalid_visual_selection} = confirm(fresh, fourth)
  end

  test "resource revisions and restart invalidate selected context without persisting a selection" do
    {_clock, opts} = fixture()
    dir = Path.join(System.tmp_dir!(), "jarvis-visual-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    opts = Keyword.put(opts, :store, {SQLite, Path.join(dir, "profile.db")})
    {:ok, server} = Jarvis.start_link(opts)

    preview =
      try do
        stream = active(server)
        assert {:ok, _} = Jarvis.enroll_resource(server, "work", "doc", "document", "Note", 1)
        assert {:ok, stream} = Stream.resource(stream, "doc", 1)
        assert {:ok, preview} = prepare(stream)
        assert preview["resource"] == %{"id" => "doc", "revision" => 1}
        assert {:ok, _} = Jarvis.observe_resource(server, "work", "doc", 2)
        assert {:error, :invalid_visual_selection} = confirm(stream, preview)
        assert {:error, :visual_source_not_current} = prepare(stream)
        assert {:ok, stream} = Stream.resource(stream, "doc", 2)
        assert {:ok, preview} = prepare(stream)
        preview
      after
        GenServer.stop(server)
      end

    {:ok, server} = Jarvis.start_link(opts)

    try do
      stream = active(server)
      assert {:error, :invalid_visual_selection} = confirm(stream, preview)
      assert {:ok, []} = Jarvis.history_summaries(server, "work")
      assert Jarvis.snapshot(server).pending_jobs == 0
    after
      GenServer.stop(server)
    end
  end
end
