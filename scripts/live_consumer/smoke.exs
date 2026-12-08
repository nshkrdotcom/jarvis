# Independent, synthetic, local-only consumer. All authority stays with this
# fixture host; the model receives no paths, user files, or executable tools.
Code.require_file(Path.join(System.fetch_env!("ROOT"), "apps/jarvis/examples/git_scan.exs"))

defmodule JarvisLiveSmoke do
  alias Jarvis.{Cognition.Route, Host.Presentation, Host.Stream}
  alias Jarvis.Core.WorldModel.{Context, Query}
  alias Jarvis.Store.SQLite

  @project "fixture"
  @text "Synthetic release note: qualification remains pending.\n"

  defmodule Executor do
    @behaviour Jarvis.Host.Executor

    @impl true
    def scan("fixture", operation_id, {registry, _}) do
      Jarvis.ExampleHost.GitScan.scan("fixture", operation_id, registry)
    end

    def scan(_, _, _), do: {:error, :unknown_project}

    @impl true
    def read_resource("fixture", "doc", 1, _, {_, fixture}) do
      {:ok, %{"revision" => 1, "text" => File.read!(Path.join(fixture, "fixture.txt"))}}
    end

    def read_resource(_, _, _, _, _), do: {:error, :unknown_resource}
  end

  def run do
    fixture = System.fetch_env!("FIXTURE")
    true = File.read!(Path.join(fixture, "fixture.txt")) == @text
    dir = System.get_env("WORLD_PROFILE") || Path.join(System.fetch_env!("RUN"), "world-profile")
    File.mkdir!(dir)
    git = System.find_executable("git") || raise "Git required"
    {:ok, registry} = Agent.start_link(fn -> %{git: git, projects: %{@project => fixture}} end)

    client =
      Inference.Client.new!(
        adapter: Inference.Adapters.Ollixir,
        model: System.fetch_env!("JARVIS_LOCAL_MODEL"),
        adapter_opts: [base_url: "http://127.0.0.1:11434"]
      )

    :local = Inference.locality(client)
    {:ok, %{status: :ok, locality: :local}} = Inference.health(client)

    route = %Route{
      id: "ollama-local",
      mode: :local,
      destination: "http://127.0.0.1:11434",
      account: "fixture",
      client: client,
      qualified?: true,
      structured?: true
    }

    opts = [
      projects: [@project],
      sources: ["desktop"],
      source_ttl_ms: 120_000,
      store: {SQLite, Path.join(dir, "profile.db")},
      executor: {Executor, {registry, fixture}},
      allow_scan_without_approval: false,
      routes: [route]
    ]

    {:ok, server} = Jarvis.start_link(opts)

    {ids, task_packet, question_packet, frame_token} =
      try do
        %{durable?: true} = Jarvis.snapshot(server)
        IO.puts("PASS: SQLite active")
        {:ok, _} = Jarvis.create_goal(server, @project, "goal", "Qualify Jarvis")
        {:ok, _} = Jarvis.create_task(server, @project, "task", "Review release note", "goal")
        {:ok, _} = Jarvis.select_task(server, @project, "task")
        :ok = Jarvis.configure_background(server, route.id)
        {:ok, initial} = Jarvis.world_changes(server)
        {:ok, stream} = Stream.open(server, "desktop", @project)
        {:ok, stream} = Stream.sample(stream, :active)
        Process.sleep(1_250)
        {:ok, _} = Stream.sample(stream, :idle)

        episode = await(server, "interpret_episode")
        [episode_evidence] = episode["context"]["evidence"]
        "task" = get_in(episode_evidence, ["data", "task_context", "task", "id"])
        {:ok, changes} = Jarvis.world_changes(server, initial["cursor"])
        true = Enum.any?(changes["changes"], &(&1["project_id"] == @project))
        IO.puts("PASS: Automatic task-aware cognition and semantic changes")

        {:ok, %{"scan_question" => %{"status" => "open"}}} = Jarvis.world_model(server, @project)
        {:ok, scan} = Jarvis.prepare_world_scan(server, @project, "scan")
        {:error, :unknown_job} = Jarvis.job(server, "scan")
        {:ok, %{status: :accepted}} = Jarvis.confirm(server, "scan", scan.digest)
        scan_record = await(server, "interpret_scan")
        {:ok, %{job: %{"status" => "verified"}}} = Jarvis.job(server, "scan")
        {:ok, scanned} = Jarvis.world_model(server, @project)

        %{
          "status" => "resolved",
          "last_operation_id" => "scan",
          "resolution_evidence_ids" => refs
        } =
          scanned["scan_question"]

        {:ok, [%{"data" => %{"facts" => facts}}]} = Query.resolve(scanned, refs)

        %{"branch" => "main", "staged" => 0, "modified" => 0, "untracked" => 1, "conflicted" => 0} =
          facts

        IO.puts("PASS: Reviewed actual Git scan resolved question")
        {:ok, _} = Jarvis.enroll_resource(server, @project, "doc", "document", "Release note", 1)

        {:ok, _} =
          Jarvis.create_question(
            server,
            @project,
            "q",
            "What does the release note report?",
            "task"
          )

        {:ok, questions} = Jarvis.task_questions(server, @project, "task")
        question_id = hd(questions["questions"])["question_id"]
        {:ok, draft} = Jarvis.plan_question_read(server, @project, question_id, 1, "doc", 1)
        {:ok, questions} = Jarvis.task_questions(server, @project, "task")

        [%{"plan_id" => draft_id, "requires_review" => true}] =
          hd(questions["questions"])["read_drafts"]

        true = draft_id == draft["id"]

        {:ok, display} = Presentation.open(server, @project, 10_000)
        {:ok, :replace, display} = Presentation.poll(display)
        {:ok, shown, _} = Presentation.current(display)

        steps = shown["task_steps"]
        Enum.each(steps["evidence_ids"], fn id -> {:ok, [_]} = Query.resolve(shown, [id]) end)

        %{"id" => step_id, "can_prepare_review" => true, "target" => %{"plan_id" => ^draft_id}} =
          Enum.find(steps["steps"], &(&1["kind"] == "review_saved_read"))

        {:ok, read, _display} = Presentation.prepare(display, step_id, "read-doc")
        {:error, :unknown_job} = Jarvis.job(server, "read-doc")
        {:ok, %{status: :accepted}} = Jarvis.confirm(server, "read-doc", read.digest)
        resource = await(server, "interpret_resource")
        [excerpt] = resource["context"]["evidence"]
        true = excerpt["data"]["text"] == @text
        "task" = get_in(excerpt, ["data", "task_context", "task", "id"])
        {:ok, %{job: %{"status" => "verified"}}} = Jarvis.job(server, "read-doc")
        {:ok, view} = Jarvis.world_model(server, @project)
        question = Enum.find(view["questions"], &(&1["kind"] == "resource_excerpt"))
        "resolved" = question["status"]
        {:ok, [^excerpt]} = Query.resolve(view, question["resolution_evidence_ids"])
        IO.puts("PASS: Reviewed real synthetic file, task context and question resolution")

        ids = Enum.sort(Enum.map([episode, scan_record, resource], & &1["id"]))
        ^ids = Enum.sort(Enum.map(view["interpretations"], & &1["id"]))
        ^ids = Enum.sort(Enum.map(Context.compile(view)["interpretations"], & &1["id"]))
        IO.puts("PASS: Retained interpretation recall")
        {:ok, packet} = Jarvis.task_resume(server, @project, "task")
        [%{"evidence_id" => episode_ref}] = packet["episodes"]
        true = episode_ref == episode_evidence["id"]
        [%{"task_excerpt_evidence_id" => excerpt_ref}] = packet["resources"]
        true = excerpt_ref == excerpt["id"]
        compiled = Context.compile(view)
        true = compiled["task_resume"] == Map.delete(packet, "evidence")

        Enum.each(packet["evidence_ids"], fn id ->
          {:ok, [_]} = Query.resolve(compiled, [id])
        end)

        IO.puts("PASS: Task resumption and complete local briefing support")
        {:ok, questions} = Jarvis.task_questions(server, @project, "task")

        %{
          "question_id" => ^question_id,
          "status" => "open",
          "read_drafts" => [],
          "acquired_evidence" => [%{"evidence_id" => ^excerpt_ref}],
          "last_acquisition" => %{"status" => "verified"}
        } = hd(questions["questions"])

        true = view["task_questions"] == Map.delete(questions, "evidence")

        Enum.each(questions["evidence_ids"], fn id ->
          {:ok, [_]} = Query.resolve(view, [id])
        end)

        {:ok, %{"disposition" => "replace", "token" => token, "view" => frame_view}} =
          Jarvis.host_frame(server, @project)

        true = frame_view["task_questions"] == Map.delete(questions, "evidence")

        {:ok, %{"disposition" => "unchanged", "view" => nil}} =
          Jarvis.host_frame(server, @project, token)

        {ids, packet, questions, token}
      after
        GenServer.stop(server)
      end

    {:ok, server} = Jarvis.start_link(opts)

    try do
      {:ok, view} = Jarvis.world_model(server, @project)
      ^ids = Enum.sort(Enum.map(view["interpretations"], & &1["id"]))
      true = Enum.all?(view["interpretations"], &(&1["status"] == "accepted"))
      :ok = Jarvis.configure_background(server, route.id)
      :ok = Jarvis.tick(server)

      %{"active" => [], "pending" => [], "retained_interpretations" => 3} =
        Jarvis.world_status(server)

      {:ok, ^task_packet} = Jarvis.task_resume(server, @project, "task")
      {:ok, ^question_packet} = Jarvis.task_questions(server, @project, "task")
      {:ok, steps} = Jarvis.task_steps(server, @project, "task")
      true = Enum.any?(steps["steps"], &(&1["kind"] == "consider_candidate_evidence"))
      Enum.each(steps["evidence_ids"], fn id -> {:ok, [_]} = Query.resolve(steps, [id]) end)

      {:ok, %{"disposition" => "replace", "token" => next_token, "view" => restored}} =
        Jarvis.host_frame(server, @project, frame_token)

      true = next_token != frame_token
      true = restored["task_steps"] == Map.delete(steps, "evidence")
      {:ok, display} = Presentation.open(server, @project, 10_000)
      {:ok, :replace, display} = Presentation.poll(display)
      {:ok, presented, _} = Presentation.current(display)
      true = presented["semantic_revision"] == restored["semantic_revision"]
      :ok = Jarvis.pause(server)

      {:ok, %{"disposition" => "clear", "reason" => "paused", "view" => nil}} =
        Jarvis.host_frame(server, @project, next_token)

      {:clear, "paused", display} = Presentation.poll(display)
      true = is_nil(display.view) and is_nil(display.token)
      {:clear, :no_scope, _} = display |> Presentation.clear() |> Presentation.poll()
      IO.puts("HOST_PRESENTATION_VERIFIED")
      IO.puts("HOST_FRAME_VERIFIED")
      IO.puts("TASK_STEP_REVIEW_VERIFIED")
      IO.puts("TASK_QUESTION_ASSISTANCE_VERIFIED")
      IO.puts("TASK_RESUMPTION_VERIFIED")
      IO.puts("PASS: SQLite restart without duplicate cognition")
      IO.puts("REAL_LOCAL_WORLD_LOOP_VERIFIED")
    after
      GenServer.stop(server)
      Agent.stop(registry)
    end
  end

  defp await(server, purpose) do
    await(server, purpose, System.monotonic_time(:millisecond) + 75_000)
  end

  defp await(server, purpose, deadline) do
    {:ok, view} = Jarvis.world_model(server, @project)
    record = Enum.find(view["interpretations"], &(&1["context"]["purpose"] == purpose))

    case record do
      %{"status" => "accepted", "context" => context, "result" => result} ->
        {:ok, [_ | _]} = Query.resolve(view, result["summary"]["evidence_ids"])
        {:ok, [_ | _]} = Query.resolve(context, result["summary"]["evidence_ids"])
        IO.puts("PASS: Local #{purpose} accepted with resolved citations")
        record

      %{"status" => status, "reason" => reason} when status != "running" ->
        raise "#{purpose} failed: #{status}/#{reason}"

      _ ->
        if System.monotonic_time(:millisecond) >= deadline, do: raise("#{purpose} timed out")
        Process.sleep(250)
        await(server, purpose, deadline)
    end
  end
end

JarvisLiveSmoke.run()
