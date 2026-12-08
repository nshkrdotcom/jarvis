defmodule Jarvis.HostFrameTest do
  use ExUnit.Case, async: true
  alias Jarvis.Host.Stream
  alias Jarvis.Store.SQLite
  alias Jarvis.Core.WorldModel.Query

  test "one scope returns complete support and unchanged tokens ignore unrelated updates" do
    clock = start_supervised!({Agent, fn -> 1_700_000_000_000 end})
    read = fn -> Agent.get(clock, & &1) end

    server =
      start_supervised!(
        {Jarvis, projects: ["work", "other"], sources: ["desktop"], clock: read, wall_clock: read}
      )

    assert {:ok, %{"disposition" => "replace", "token" => initial, "view" => view}} =
             Jarvis.host_frame(server, "work")

    assert view["project_id"] == "work"
    assert {:ok, _} = Jarvis.create_task(server, "other", "other-task", "Other private task")

    assert {:ok, %{"disposition" => "unchanged", "token" => ^initial, "view" => nil}} =
             Jarvis.host_frame(server, "work", initial)

    assert {:ok, _} = Jarvis.create_task(server, "work", "task", "Review fixture")
    assert {:ok, _} = Jarvis.select_task(server, "work", "task")
    assert {:ok, stream} = Stream.open(server, "desktop", "work")
    assert {:ok, stream} = Stream.sample(stream, :active)

    assert {:ok, %{"disposition" => "replace", "token" => active, "view" => view}} =
             Jarvis.host_frame(server, "work", initial)

    refute active == initial
    assert view["task_resume"]["task_id"] == "task"
    assert Enum.all?(view["evidence"], &(&1["project_id"] == "work"))

    for id <- view["task_steps"]["evidence_ids"] do
      assert {:ok, [_]} = Query.resolve(view, [id])
    end

    Agent.update(clock, &(&1 + 100))
    assert {:ok, _} = Stream.sample(stream, :active)

    assert {:ok, %{"disposition" => "unchanged", "token" => ^active, "view" => nil}} =
             Jarvis.host_frame(server, "work", active)

    assert {:ok, %{"disposition" => "replace", "view" => other}} =
             Jarvis.host_frame(server, "other", active)

    assert other["project_id"] == "other"
    assert Enum.all?(other["evidence"], &(&1["project_id"] == "other"))
    assert {:error, :invalid_host_frame} = Jarvis.host_frame(server, "work", %{})
  end

  test "pause, missed pause/resume and scope removal revoke presentation caches" do
    server = start_supervised!({Jarvis, projects: ["work"]})
    assert {:ok, %{"token" => initial, "view" => original}} = Jarvis.host_frame(server, "work")
    assert :ok = Jarvis.pause(server)

    assert {:ok, %{"disposition" => "clear", "reason" => "paused", "token" => nil, "view" => nil}} =
             Jarvis.host_frame(server, "work", initial)

    assert :ok = Jarvis.resume(server)

    assert {:ok, %{"disposition" => "replace", "token" => resumed, "view" => view}} =
             Jarvis.host_frame(server, "work", initial)

    assert view["semantic_revision"] == original["semantic_revision"]
    refute resumed == initial
    assert :ok = Jarvis.pause(server)
    assert :ok = Jarvis.resume(server)

    assert {:ok, %{"disposition" => "replace", "token" => next}} =
             Jarvis.host_frame(server, "work", resumed)

    refute next == resumed
    assert :ok = Jarvis.pause(server)
    assert :ok = Jarvis.forget_project(server, "work")
    assert :ok = Jarvis.resume(server)

    assert {:ok,
            %{
              "disposition" => "clear",
              "reason" => "unknown_project",
              "token" => nil,
              "view" => nil
            }} =
             Jarvis.host_frame(server, "work", next)
  end

  test "SQLite restart replaces the cache even when retained semantic state is unchanged" do
    dir = Path.join(System.tmp_dir!(), "jarvis-frame-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    opts = [projects: ["work"], store: {SQLite, Path.join(dir, "profile.db")}]
    {:ok, server} = Jarvis.start_link(opts)

    {token, revision} =
      try do
        assert {:ok, _} = Jarvis.create_task(server, "work", "task", "Resume fixture")
        assert {:ok, _} = Jarvis.select_task(server, "work", "task")
        assert {:ok, %{"token" => token, "view" => view}} = Jarvis.host_frame(server, "work")
        {token, view["semantic_revision"]}
      after
        GenServer.stop(server)
      end

    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert {:ok, %{"disposition" => "replace", "token" => next, "view" => view}} =
               Jarvis.host_frame(server, "work", token)

      refute token == next
      assert view["semantic_revision"] == revision
      assert view["task_resume"]["task_id"] == "task"

      assert {:ok, %{"disposition" => "unchanged", "view" => nil}} =
               Jarvis.host_frame(server, "work", next)
    after
      GenServer.stop(server)
    end
  end
end
