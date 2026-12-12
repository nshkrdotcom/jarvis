defmodule Jarvis.HostPresentationTest do
  use ExUnit.Case, async: true
  alias Jarvis.Host.Presentation

  test "scope and lease are explicit; local clear cannot silently reopen a cache" do
    server = start_supervised!({Jarvis, projects: ["work", "other"]})
    assert {:error, :invalid_presentation} = Presentation.open(server, "work", 0)
    assert {:ok, cache} = Presentation.open(server, "work", 1_000)
    assert {:clear, :no_frame} = Presentation.current(cache)
    assert {:ok, :replace, cache} = Presentation.poll(cache)
    assert {:ok, %{"project_id" => "work"} = view, deadline} = Presentation.current(cache)
    assert {:ok, _} = Jarvis.create_task(server, "other", "task", "Other project")
    assert {:ok, :unchanged, cache} = Presentation.poll(cache)
    assert {:ok, ^view, renewed} = Presentation.current(cache)
    assert renewed >= deadline

    assert {:ok, ^view, ^renewed} = Presentation.current(cache, renewed - 1)
    assert {:clear, :lease_expired} = Presentation.current(cache, renewed)
    cache = %{cache | expires_at_ms: System.monotonic_time(:millisecond) - 1}
    assert {:ok, :replace, cache} = Presentation.poll(cache)
    assert {:ok, cache} = Presentation.select(cache, "other")
    assert {:clear, :no_frame} = Presentation.current(cache)
    assert {:ok, :replace, cache} = Presentation.poll(cache)
    assert {:ok, %{"project_id" => "other"}, _} = Presentation.current(cache)

    cache = Presentation.clear(cache)
    assert {:clear, :no_scope, cache} = Presentation.poll(cache)
    assert cache.view == nil and cache.token == nil and cache.project_id == nil
    assert {:ok, cache} = Presentation.select(cache, "work")
    assert {:ok, :replace, cache} = Presentation.poll(cache)
    assert {:ok, %{"project_id" => "work"}, _} = Presentation.current(cache)
  end

  test "pause, blocked runtime and replacement PID fail closed" do
    {:ok, server} = Jarvis.start_link(projects: ["work"])

    cache =
      try do
        assert {:ok, cache} = Presentation.open(server, "work", 1_000)
        assert {:ok, :replace, cache} = Presentation.poll(cache)
        assert :ok = Jarvis.pause(server)
        assert {:clear, "paused", cache} = Presentation.poll(cache)
        assert cache.token == nil and cache.view == nil
        assert :ok = Jarvis.resume(server)
        assert {:ok, :replace, cache} = Presentation.poll(cache)
        :ok = :sys.suspend(server)

        cache =
          try do
            assert {:clear, reason, cache} = Presentation.poll(cache)
            assert reason in [:poll_expired, :runtime_unavailable]
            assert cache.token == nil and cache.view == nil
            cache
          after
            :sys.resume(server)
          end

        assert {:ok, :replace, cache} = Presentation.poll(cache)
        cache
      after
        GenServer.stop(server)
      end

    assert {:clear, :runtime_unavailable} = Presentation.current(cache)
    assert {:clear, :runtime_unavailable, cleared} = Presentation.poll(cache)
    assert cleared.view == nil and cleared.token == nil

    next = start_supervised!({Jarvis, projects: ["work"]})
    assert {:clear, :runtime_unavailable, _} = Presentation.poll(cleared)
    assert {:ok, reopened} = Presentation.open(next, "work")
    assert {:ok, :replace, reopened} = Presentation.poll(reopened)
    assert {:ok, %{"project_id" => "work"}, _} = Presentation.current(reopened)
  end
end
