# From apps/jarvis: mix run ../../scripts/sustained_workload.exs /fresh/private/path
# A synthetic, accelerated clock and in-process host executor; actual SQLite,
# runtime transitions, reviewed operations and recovery. Never reads user files.
defmodule Jarvis.SustainedWorkload do
  alias Jarvis.Core.WorldModel.Acquisition
  alias Jarvis.Host.Stream
  alias Jarvis.Store.SQLite

  @start 1_700_000_000_000
  @rounds 640

  defmodule Host do
    @behaviour Jarvis.Host.Executor

    @impl true
    def scan("work", _, clock) do
      value = Agent.get(clock, & &1)

      {:ok,
       %{
         "branch" => "main",
         "staged" => 0,
         "modified" => div(value, 301_000) |> rem(100_000),
         "untracked" => 0,
         "conflicted" => 0
       }}
    end

    @impl true
    def read_resource("work", "doc", revision, _, _) do
      {:ok, %{"revision" => revision, "text" => "Synthetic revision #{revision}."}}
    end
  end

  def run([directory]) do
    directory = Path.expand(directory)
    File.mkdir!(directory)
    File.chmod!(directory, 0o700)
    path = Path.join(directory, "profile.db")
    {:ok, clock} = Agent.start_link(fn -> @start end)
    read = fn -> Agent.get(clock, & &1) end

    opts = [
      name: __MODULE__.Runtime,
      projects: ["work"],
      sources: ["desktop"],
      clock: read,
      wall_clock: read,
      store: {SQLite, path},
      executor: {Host, clock},
      allow_scan_without_approval: false,
      episode_limit: 64
    ]

    {:ok, _} = Jarvis.start_link(opts)
    server = __MODULE__.Runtime
    started = System.monotonic_time(:millisecond)

    {first, last, times, capacity, coverage, epoch, history_capacity, storage} =
      try do
        {:ok, _} = Jarvis.create_task(server, "work", "task", "Synthetic workload")
        {:ok, _} = Jarvis.select_task(server, "work", "task")
        {:ok, _} = Jarvis.enroll_resource(server, "work", "doc", "document", "Fixture", 1)
        {:ok, _} = Jarvis.create_question(server, "work", "q", "What changed?", "task")
        question_id = Acquisition.user_id("work", "q")

        {first, last, times} =
          Enum.reduce(1..@rounds, {nil, nil, []}, fn n, {first, _, times} ->
            begin_ms = System.monotonic_time(:millisecond)
            Agent.update(clock, &(&1 + 301_000))
            :ok = Jarvis.tick(server)

            if n > 1 do
              {:ok, _} = Jarvis.observe_resource(server, "work", "doc", n)
            end

            {:ok, stream} = Stream.open(server, "desktop", "work")
            {:ok, stream} = Stream.sample(stream, :active)
            {:ok, stream} = Stream.resource(stream, "doc", n)
            Agent.update(clock, &(&1 + 1_000))
            {:ok, stream} = Stream.sample(stream, :idle)
            :ok = Stream.close(stream)

            {:ok, scan} = Jarvis.prepare_world_scan(server, "work")
            verify(server, scan)
            {:ok, _} = Jarvis.plan_question_read(server, "work", question_id, 1, "doc", n)
            {:ok, steps} = Jarvis.task_steps(server, "work", "task")

            %{"id" => step_id, "can_prepare_review" => true} =
              Enum.find(steps["steps"], &(&1["kind"] == "review_saved_read"))

            {:ok, excerpt} = Jarvis.prepare_task_step(server, "work", "task", step_id)
            verify(server, excerpt)

            if rem(n, 160) == 0 and n < @rounds do
              {:ok, packet} = Jarvis.task_steps(server, "work", "task")
              {:ok, %{"epoch" => before_epoch}} = Jarvis.world_changes(server)
              GenServer.stop(server)
              {:ok, _} = Jarvis.start_link(opts)
              {:ok, ^packet} = Jarvis.task_steps(server, "work", "task")
              {:ok, %{"epoch" => after_epoch}} = Jarvis.world_changes(server)
              check!(before_epoch != after_epoch, "intermediate runtime epoch")
              {:ok, %{job: %{"status" => "verified"}}} = Jarvis.job(server, excerpt.operation_id)
            end

            if rem(n, 80) == 0 do
              status = Jarvis.world_status(server)

              IO.puts(
                "Round #{n}/#{@rounds}; retained jobs: #{status["operation_capacity"]["retained"]}"
              )
            end

            elapsed = System.monotonic_time(:millisecond) - begin_ms
            {first || scan, excerpt, [elapsed | times]}
          end)

        capacity = Jarvis.world_status(server)["operation_capacity"]
        check!(capacity["managed_read_serial"] == 2 * @rounds, "managed serial")
        check!(capacity["retained"] == 130, "bounded terminal and pinned jobs")
        check!(capacity["receipts"] == 130, "bounded receipts")
        check!(capacity["managed_retained"] == 130, "managed count")
        {:error, :unknown_job} = Jarvis.job(server, first.operation_id)
        {:error, :unknown_preview} = Jarvis.confirm(server, first.operation_id, first.digest)

        {:ok, %{"coverage" => %{"interval_count" => 64, "union_ms" => 64_000}} = coverage} =
          Jarvis.activity_coverage(server, "work", @start, read.() + 1)

        {:ok, %{"reset_required" => true, "epoch" => epoch}} = Jarvis.world_changes(server, 0)
        history_capacity = Jarvis.world_status(server)["resource_history_capacity"]
        check!(history_capacity["resource_focus"]["retained"] == 128, "bounded focus history")

        check!(
          history_capacity["resource_revision"]["retained"] == 128,
          "bounded revision history"
        )

        {first, last, times, capacity, coverage, epoch, history_capacity, storage(path)}
      after
        if Process.whereis(server), do: GenServer.stop(server)
      end

    {:ok, restarted} = Jarvis.start_link(opts)

    try do
      {:ok, ^coverage} = Jarvis.activity_coverage(restarted, "work", @start, read.() + 1)
      {:ok, %{"epoch" => new_epoch}} = Jarvis.world_changes(restarted)
      check!(epoch != new_epoch, "runtime epoch changed")
      {:error, :unknown_preview} = Jarvis.confirm(restarted, first.operation_id, first.digest)
      {:ok, %{job: %{"status" => "verified"}}} = Jarvis.job(restarted, last.operation_id)
      {:ok, preview} = Jarvis.prepare_world_scan(restarted, "work")
      check!(preview.operation_id == "wm-read-#{2 * @rounds + 1}", "serial survived restart")
      :ok = Jarvis.deny(restarted, preview.operation_id)
      {:ok, %{"active_resources" => []}} = Jarvis.world_model(restarted, "work")

      {:ok, packet} = Jarvis.task_resume(restarted, "work", "task")
      check!(packet["retained_counts"]["episodes"] == 64, "retained task episodes")
      check!(length(packet["episodes"]) == 2, "bounded task resume episodes")
      check!(length(packet["resources"]) == 1, "deduplicated task resource")
      [resource] = packet["resources"]
      check!(resource["last_reported_revision"] == @rounds, "reported resource revision")
      check!(is_binary(resource["task_excerpt_evidence_id"]), "current task excerpt")

      {:ok, questions} = Jarvis.task_questions(restarted, "work", "task")

      [
        %{
          "status" => "open",
          "last_acquisition" => %{"status" => "verified", "resource_revision_matches" => true},
          "acquired_evidence" => [
            %{"resource_revision" => @rounds, "question_revision_matches" => true}
          ]
        }
      ] = questions["questions"]

      {:ok, steps} = Jarvis.task_steps(restarted, "work", "task")
      [%{"kind" => "consider_candidate_evidence", "can_prepare_review" => false}] = steps["steps"]
      check!(steps["selected"] and steps["readiness"] == "ready", "task step state")

      Enum.each(steps["evidence_ids"], fn id ->
        {:ok, [_]} = Jarvis.Core.WorldModel.Query.resolve(steps, [id])
      end)

      report = %{
        "scenario" => "accelerated synthetic workload; real SQLite; no model inference",
        "rounds" => @rounds,
        "task_step_reviewed_reads" => @rounds,
        "intermediate_restarts" => div(@rounds - 1, 160),
        "synthetic_elapsed_ms" => read.() - @start,
        "task_step_evidence_count" => length(steps["evidence"]),
        "reviewed_operations" => 2 * @rounds,
        "elapsed_ms" => System.monotonic_time(:millisecond) - started,
        "round_p50_ms" => percentile(times, 50),
        "round_p95_ms" => percentile(times, 95),
        "round_max_ms" => Enum.max(times),
        "operation_capacity" => capacity,
        "resource_history_capacity" => history_capacity,
        "task_resume_retained_counts" => packet["retained_counts"],
        "task_resume_evidence_count" => length(packet["evidence"]),
        "task_question_retained_counts" => questions["retained_counts"],
        "task_question_evidence_count" => length(questions["evidence"]),
        "retained_complete_interval_ms" => coverage["coverage"]["union_ms"],
        "storage_before_restart" => storage,
        "storage_after_restart" => storage(path)
      }

      File.write!(Path.join(directory, "report.json"), JSON.encode!(report) <> "\n")
      IO.puts(JSON.encode!(report))
      IO.puts("TASK_STEP_WORKLOAD_VERIFIED")
      IO.puts("SUSTAINED_WORKLOAD_VERIFIED")
    after
      GenServer.stop(restarted)
      Agent.stop(clock)
    end
  end

  def run(_), do: raise("Provide one fresh private output directory")

  defp verify(server, preview) do
    {:ok, %{status: :accepted}} = Jarvis.confirm(server, preview.operation_id, preview.digest)
    await(server, preview.operation_id, 1_000)
  end

  defp await(_, _, 0), do: raise("Operation did not settle")

  defp await(server, id, attempts) do
    case Jarvis.job(server, id) do
      {:ok, %{job: %{"status" => "verified"}}} ->
        :ok

      {:ok, %{job: %{"status" => status}}} when status in ~w(pending running) ->
        Process.sleep(10)
        await(server, id, attempts - 1)

      other ->
        raise "Unexpected operation outcome: #{inspect(other)}"
    end
  end

  defp storage(path) do
    Map.new([path, path <> "-wal", path <> "-shm"], fn file ->
      bytes =
        case File.stat(file) do
          {:ok, stat} -> stat.size
          {:error, :enoent} -> 0
        end

      {Path.basename(file), bytes}
    end)
  end

  defp percentile(values, p) do
    sorted = Enum.sort(values)
    Enum.at(sorted, div(length(sorted) * p + 99, 100) - 1)
  end

  defp check!(true, _), do: :ok
  defp check!(false, name), do: raise("Workload invariant failed: #{name}")
end

Jarvis.SustainedWorkload.run(System.argv())
