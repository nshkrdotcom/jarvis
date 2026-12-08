# Run from the existing external Ollixir consumer project. Synthetic revision
# reports only; no private files, paths in evidence, or remote route.
defmodule JarvisHistorySummarySmoke do
  alias Jarvis.Cognition.Route
  alias Jarvis.Core.WorldModel.Query
  alias Jarvis.Store.SQLite

  @now 1_700_000_000_000
  @period 60_000
  @settings %{"interval_ms" => @period, "lookback_ms" => 600_000}

  def run(dir) do
    File.mkdir!(dir)
    {:ok, clock} = Agent.start_link(fn -> @now end)
    read = fn -> Agent.get(clock, & &1) end
    model = System.fetch_env!("JARVIS_LOCAL_MODEL")

    client =
      Inference.Client.new!(
        adapter: Inference.Adapters.Ollixir,
        model: model,
        adapter_opts: [base_url: "http://127.0.0.1:11434"]
      )

    :local = Inference.locality(client)
    {:ok, %{status: :ok, locality: :local}} = Inference.health(client)

    route = %Route{
      id: "ollama-history",
      mode: :local,
      destination: "http://127.0.0.1:11434",
      account: "fixture",
      client: client,
      qualified?: true,
      structured?: true
    }

    opts = [
      projects: ["fixture"],
      clock: read,
      wall_clock: read,
      store: {SQLite, Path.join(dir, "profile.db")},
      routes: [route]
    ]

    {:ok, server} = Jarvis.start_link(opts)

    record =
      try do
        {:ok, _} = Jarvis.enroll_resource(server, "fixture", "doc", "document", "Fixture note", 1)
        Agent.update(clock, &(&1 + 1_000))
        {:ok, _} = Jarvis.observe_resource(server, "fixture", "doc", 2)
        Agent.update(clock, &(&1 + 1_000))
        {:ok, _} = Jarvis.observe_resource(server, "fixture", "doc", 3)
        :ok = Jarvis.configure_background(server, route.id)
        {:ok, nil} = Jarvis.history_schedule(server, "fixture")

        {:ok, %{"next_due_at_ms" => due}} =
          Jarvis.configure_history_schedule(server, "fixture", 0, @settings)

        Agent.update(clock, &(&1 + @period))
        :ok = Jarvis.tick(server)

        {:ok, %{"last_outcome" => "admitted", "last_summary_id" => id}} =
          Jarvis.history_schedule(server, "fixture")

        IO.puts("Periodic history synthesis admitted: #{id}")
        record = await(server, id, 120_000)
        %{"status" => "accepted", "context" => context, "result" => result} = record
        %{"purpose" => "summarize_history", "evidence" => [_, _]} = context
        {:ok, [_, _]} = Query.resolve(context, result["summary"]["evidence_ids"])
        %{"from_ms" => from, "until_ms" => ^due} = context["window"]
        {:ok, ^record} = Jarvis.request_history_summary(server, "fixture", from, due)
        IO.inspect(record, label: "Accepted synthetic window summary")
        record
      after
        GenServer.stop(server)
      end

    {:ok, server} = Jarvis.start_link(opts)

    try do
      {:ok, ^record} = Jarvis.history_summary(server, "fixture", record["id"])
      {:ok, %{"status" => "route_unselected"}} = Jarvis.history_schedule(server, "fixture")
      Agent.update(clock, &(&1 + @period))
      :ok = Jarvis.tick(server)
      {:ok, [^record]} = Jarvis.history_summaries(server, "fixture")
      :ok = Jarvis.configure_background(server, route.id)
      {:ok, %{"last_outcome" => "no_new_evidence"}} = Jarvis.history_schedule(server, "fixture")
      {:ok, [^record]} = Jarvis.history_summaries(server, "fixture")
      :ok = Jarvis.pause(server)
      :ok = Jarvis.clear_history(server, "fixture")
      {:error, :unknown_history_summary} = Jarvis.history_summary(server, "fixture", record["id"])
      {:ok, nil} = Jarvis.history_schedule(server, "fixture")
      IO.puts("REAL_LOCAL_HISTORY_SUMMARY_VERIFIED")
      IO.puts("REAL_LOCAL_PERIODIC_HISTORY_VERIFIED")
    after
      GenServer.stop(server)
    end
  end

  defp await(server, id, remaining) when remaining > 0 do
    case Jarvis.history_summary(server, "fixture", id) do
      {:ok, %{"status" => "running"}} ->
        Process.sleep(250)
        await(server, id, remaining - 250)

      {:ok, %{"status" => "accepted"} = record} ->
        record

      other ->
        raise "History synthesis failed: #{inspect(other)}"
    end
  end

  defp await(_, _, _), do: raise("History synthesis did not settle")
end

case System.argv() do
  [dir] -> JarvisHistorySummarySmoke.run(Path.expand(dir))
  _ -> raise "Usage: mix run history_summary_smoke.exs PRIVATE_OUTPUT_DIR"
end
