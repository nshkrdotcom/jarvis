# Real clock, real local Ollixir, private synthetic SQLite profile. No user
# resources, manual ticks, clock injection, background process or model pull.
defmodule JarvisWallClockSmoke do
  alias Jarvis.{Cognition.Route, Host.Stream}
  alias Jarvis.Core.WorldModel.Query
  alias Jarvis.Store.SQLite

  @project "fixture"
  @activity "activity-fixture"
  @period 60_000
  @ttl 3_000

  def run(dir) do
    File.mkdir!(dir)
    started = System.monotonic_time(:millisecond)

    client =
      Inference.Client.new!(
        adapter: Inference.Adapters.Ollixir,
        model: System.fetch_env!("JARVIS_LOCAL_MODEL"),
        adapter_opts: [base_url: "http://127.0.0.1:11434"]
      )

    :local = Inference.locality(client)
    {:ok, %{status: :ok, locality: :local}} = Inference.health(client)

    route = %Route{
      id: "ollama-clock",
      mode: :local,
      destination: "http://127.0.0.1:11434",
      account: "fixture",
      client: client,
      qualified?: true,
      structured?: true
    }

    opts = [
      projects: [@project, @activity],
      sources: ["desktop"],
      source_ttl_ms: @ttl,
      store: {SQLite, Path.join(dir, "profile.db")},
      routes: [route]
    ]

    {:ok, server} = Jarvis.start_link(opts)

    {record, token, episode_ms, admission_lag, quiet_lag} =
      try do
        {:ok, stream} = Stream.open(server, "desktop", @activity)
        {:ok, stream} = Stream.sample(stream, :active)
        Process.sleep(1_100)
        {:ok, stream} = Stream.sample(stream, :active)
        {:ok, %{"token" => active_token, "view" => active}} = Jarvis.host_frame(server, @activity)
        true = focus(active) == "observed"
        # No runtime calls in this interval. Snapshot does not expire sources;
        # the first read must observe the already-completed timer transition.
        Process.sleep(@ttl + 500)
        %{sources: %{"desktop" => %{connected?: false}}} = Jarvis.snapshot(server)

        {:ok, [%{"duration_ms" => duration, "reason" => "disconnect"}]} =
          Jarvis.activity_history(server, @activity)

        true = duration >= 1_000 and duration < @ttl
        {:error, :disconnected} = Stream.sample(stream, :active)

        {:ok, %{"disposition" => "replace", "view" => expired}} =
          Jarvis.host_frame(server, @activity, active_token)

        true = focus(expired) == "unknown"
        IO.puts("PASS: Unattended source expiry and committed activity boundary")

        {:ok, _} = Jarvis.enroll_resource(server, @project, "doc", "document", "Fixture note", 1)
        Process.sleep(20)
        {:ok, _} = Jarvis.observe_resource(server, @project, "doc", 2)
        Process.sleep(20)
        {:ok, _} = Jarvis.observe_resource(server, @project, "doc", 3)
        :ok = Jarvis.configure_background(server, route.id)

        {:ok, %{"next_due_at_ms" => due}} =
          Jarvis.configure_history_schedule(server, @project, 0, %{
            "interval_ms" => @period,
            "lookback_ms" => 600_000
          })

        IO.puts("Waiting for the autonomous real-clock schedule (60 seconds).")
        sleep_until(due + 2_000)

        # This API returns the durable row before after_transition; it cannot
        # report admission from maintenance triggered by this very read.
        {:ok,
         %{
           "last_outcome" => "admitted",
           "last_summary_id" => id,
           "evaluated_until_ms" => evaluated,
           "next_due_at_ms" => second_due
         }} = Jarvis.history_schedule(server, @project)

        true = evaluated >= due
        lag = evaluated - due
        record = await(server, id, System.monotonic_time(:millisecond) + 65_000)

        {:ok, [_, _]} =
          Query.resolve(record["context"], record["result"]["summary"]["evidence_ids"])

        {:ok, %{"token" => token, "view" => view}} = Jarvis.host_frame(server, @project)
        true = view["latest_history_summary"]["id"] == id

        {:ok, %{"disposition" => "unchanged", "view" => nil}} =
          Jarvis.host_frame(server, @project, token)

        IO.puts("PASS: Real-clock periodic synthesis accepted; checking next unchanged period.")

        sleep_until(second_due + 2_000)

        {:ok,
         %{
           "last_outcome" => "no_new_evidence",
           "last_summary_id" => ^id,
           "evaluated_until_ms" => quiet
         }} = Jarvis.history_schedule(server, @project)

        true = quiet >= second_due
        {:ok, [^record]} = Jarvis.history_summaries(server, @project)
        {record, token, duration, lag, quiet - second_due}
      after
        GenServer.stop(server)
      end

    {:ok, server} = Jarvis.start_link(opts)

    try do
      {:ok, %{"status" => "route_unselected", "last_outcome" => "no_new_evidence"}} =
        Jarvis.history_schedule(server, @project)

      {:ok, [^record]} = Jarvis.history_summaries(server, @project)

      {:ok, %{"disposition" => "replace", "token" => next, "view" => view}} =
        Jarvis.host_frame(server, @project, token)

      true = token != next and view["latest_history_summary"]["id"] == record["id"]
      :ok = Jarvis.pause(server)

      {:ok, %{"disposition" => "clear", "reason" => "paused", "token" => nil, "view" => nil}} =
        Jarvis.host_frame(server, @project, next)

      report = %{
        "scenario" => "real-clock synthetic local-runtime smoke",
        "elapsed_ms" => System.monotonic_time(:millisecond) - started,
        "source_ttl_ms" => @ttl,
        "closed_episode_ms" => episode_ms,
        "period_ms" => @period,
        "timer_admission_lag_ms" => admission_lag,
        "unchanged_period_lag_ms" => quiet_lag,
        "accepted_summaries" => 1,
        "unchanged_periods" => 1,
        "sqlite_restarts" => 1,
        "manual_ticks" => 0,
        "native" => false
      }

      File.write!(Path.join(dir, "report.json"), JSON.encode!(report) <> "\n")
      IO.puts(JSON.encode!(report))
      IO.puts("REAL_CLOCK_LOCAL_RUNTIME_VERIFIED")
    after
      GenServer.stop(server)
    end
  end

  defp focus(view),
    do: Enum.find(view["assertions"], &(&1["predicate"] == "activity.focus"))["value"]

  defp sleep_until(at_ms) do
    Process.sleep(max(0, at_ms - System.system_time(:millisecond)))
  end

  defp await(server, id, deadline) do
    case Jarvis.history_summary(server, @project, id) do
      {:ok, %{"status" => "accepted"} = record} ->
        record

      {:ok, %{"status" => "running"}} ->
        if System.monotonic_time(:millisecond) >= deadline, do: raise("Summary timed out")
        Process.sleep(250)
        await(server, id, deadline)

      {:ok, %{"status" => status, "reason" => reason}} ->
        raise "Summary failed: #{status}/#{reason}"

      {:error, reason} ->
        raise "Summary unavailable: #{reason}"
    end
  end
end

case System.argv() do
  [dir] -> JarvisWallClockSmoke.run(Path.expand(dir))
  _ -> raise "Usage: mix run wall_clock_smoke.exs PRIVATE_OUTPUT_DIR"
end
