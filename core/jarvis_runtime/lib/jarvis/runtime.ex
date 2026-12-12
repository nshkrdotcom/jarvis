defmodule Jarvis.Runtime do
  @moduledoc false
  use GenServer
  alias Jarvis.{Capability, Command, Contract}
  alias Jarvis.Core.{Ledger, Policy, Review, Workflow, World, WorldModel}
  alias Jarvis.Cognition

  alias Jarvis.Core.WorldModel.{
    Acquisition,
    History,
    HistorySchedule,
    Intent,
    Knowledge,
    Planning,
    ResourceHistory,
    Resources,
    Resumption,
    TaskQuestions,
    TaskSteps,
    VisualSelection,
    WorkMemory
  }

  alias Jarvis.Cognition.{Request, Route}

  @approval_ms 60_000
  @max_previews 32
  @max_runs 4
  @max_results 32
  @scan_timeout 15_000
  @policy_version 1
  @attention_limit 32
  @change_limit 128
  @interpret_timeout 60_000
  @attention_cooldown 60_000
  @min_episode_ms 1_000

  alias Jarvis.Diagnostics, as: Trace

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, Keyword.take(opts, [:name]))

  @impl true
  def init(opts) do
    if recorder = opts[:diagnostics], do: Trace.attach(recorder)
    Process.flag(:sensitive, true)
    # Supervisor shutdown must run terminate/2 and close the durable store.
    Process.flag(:trap_exit, true)
    clock = Keyword.get(opts, :clock, fn -> System.monotonic_time(:millisecond) end)
    wall = Keyword.get(opts, :wall_clock, fn -> System.system_time(:millisecond) end)
    ttl = Keyword.get(opts, :source_ttl_ms, 15_000)
    {store, config} = Keyword.get(opts, :store, {Jarvis.Store.Memory, nil})
    executor = Keyword.get(opts, :executor)
    profile = Keyword.get(opts, :profile, "default")

    with true <- is_function(clock, 0) and is_function(wall, 0),
         true <- is_integer(ttl) and ttl in 100..300_000,
         true <- Contract.id?(profile),
         true <- valid_executor?(executor),
         {:ok, enabled} <- enabled_capabilities(Keyword.get(opts, :enabled_capabilities, :all)),
         auto_scan when is_boolean(auto_scan) <-
           Keyword.get(opts, :allow_scan_without_approval, true),
         {:ok, routes} <-
           routes(Keyword.get(opts, :routes, []), Keyword.get(opts, :test_mode, false)),
         background_route = Keyword.get(opts, :background_route),
         :ok <- validate_background_route(routes, background_route),
         {:ok, world} <- World.new(opts),
         {:ok, store_ref} <- startup_step(:store_open, fn -> store.open(config) end),
         {:ok, ledger} <- startup_step(:store_load, fn -> store.load(store_ref) end),
         true <- startup_step(:ledger_validate, fn -> Ledger.valid?(ledger) end),
         true <- startup_step(:profile_match, fn -> ledger["profile"] in [nil, profile] end),
         {:ok, workers} <- Task.Supervisor.start_link(max_children: @max_runs) do
      now = wall.()

      {:ok, initial} =
        startup_step(:ledger_recover, fn ->
          initial =
            Enum.reduce(
              world.projects,
              Ledger.recover(ledger, now, world.episode_limit),
              &Ledger.enroll(&2, &1)
            )
            |> Map.put("profile", profile)

          {:ok, initial}
        end)

      # Host enrollment is authoritative: old stored projects do not enroll themselves.
      state = %{
        world: world,
        ledger: ledger,
        store: store,
        store_ref: store_ref,
        storage_ok?: true,
        clock: clock,
        wall: wall,
        anchor_mono: clock.(),
        anchor_wall: now,
        ttl: ttl,
        workers: workers,
        executor: executor,
        routes: routes,
        profile: profile,
        session: nonce(),
        enabled: enabled,
        auto_scan?: auto_scan,
        previews: %{},
        visual_selections: %{},
        runs: %{},
        active: %{},
        results: %{},
        result_order: [],
        work_answers: %{},
        work_answer_order: [],
        review_candidates: %{},
        review_pending: nil,
        background_route: background_route,
        attention: [],
        work_result: nil,
        checkout_owner: nil,
        attention_last: %{},
        attention_dropped: 0,
        model_key: nil,
        model_scope_keys: %{},
        models: %{},
        change_cursor: 0,
        change_epoch: nonce(),
        changes: [],
        tick: nil
      }

      case commit_initial(state, initial) do
        {:ok, next} ->
          {:ok, next} =
            project_startup_models(next)

          Trace.emit(:runtime_started, %{
            component: :runtime,
            revision: next.ledger["revision"],
            project_count: MapSet.size(world.projects),
            status: world.mode,
            paused: false
          })

          {:ok, next}

        {:error, _} ->
          Trace.emit(:runtime_start_failed, %{component: :runtime, reason: :store_write_failed})
          {:stop, :store_write_failed}
      end
    else
      failure ->
        Trace.emit(
          :runtime_start_failed,
          Map.merge(%{component: :runtime}, Trace.outcome(failure))
        )

        {:stop, :invalid_or_unavailable_configuration}
    end
  end

  defp startup_step(stage, fun) do
    started = System.monotonic_time(:millisecond)
    Trace.emit(:runtime_start_phase, %{component: :runtime, stage: stage, status: :started})
    result = fun.()

    outcome =
      case result do
        true -> %{status: :ok}
        false -> %{status: :error, reason: :startup_validation_failed}
        _ -> Trace.outcome(result)
      end

    fields =
      Map.merge(outcome, %{
        component: :runtime,
        stage: stage,
        duration_ms: System.monotonic_time(:millisecond) - started
      })

    Trace.emit(:runtime_start_phase, fields)
    if outcome.status != :ok, do: Trace.emit(:runtime_start_failed, fields)
    result
  rescue
    error ->
      Trace.exception(:runtime_start_failed, error, __STACKTRACE__, %{
        component: :runtime,
        stage: stage,
        status: :error
      })

      reraise error, __STACKTRACE__
  end

  defp enabled_capabilities(:all), do: {:ok, MapSet.new(Enum.map(Capability.catalog(), & &1.id))}

  defp enabled_capabilities(ids) when is_list(ids) and length(ids) <= 16 do
    if Enum.all?(ids, &match?({:ok, _}, Capability.lookup(&1))) and Enum.uniq(ids) == ids,
      do: {:ok, MapSet.new(ids)},
      else: {:error, :invalid_capability_policy}
  end

  defp enabled_capabilities(_), do: {:error, :invalid_capability_policy}

  defp valid_executor?(nil), do: true

  defp valid_executor?({module, _}),
    do: is_atom(module) and Code.ensure_loaded?(module) and function_exported?(module, :scan, 3)

  defp valid_executor?(_), do: false

  defp routes(list, test?) when is_list(list) and length(list) <= 16 do
    Enum.reduce_while(list, {:ok, %{}}, fn route, {:ok, acc} ->
      if Route.validate(route) == :ok and (route.mode != :test or test? == true) and
           not Map.has_key?(acc, route.id) do
        {:cont, {:ok, Map.put(acc, route.id, route)}}
      else
        {:halt, {:error, :invalid_routes}}
      end
    end)
  end

  defp routes(_, _), do: {:error, :invalid_routes}

  @impl true
  def handle_call(message, from, state) do
    if checkout_sender?(state, message, elem(from, 0)) do
      {:reply, reply, next} = dispatch_call(message, from, state)
      {:reply, reply, after_transition(state, next)}
    else
      Trace.emit(:checkout_authority, %{
        component: :runtime,
        status: :denied,
        reason: :checkout_owner_required
      })

      {:reply, {:error, :checkout_owner_required}, state}
    end
  end

  defp checkout_sender?(%{world: %{checkout_source: nil}}, _, _), do: true

  defp checkout_sender?(state, message, pid) do
    source = state.world.checkout_source

    checkout? =
      case message do
        {:connect, ^source} ->
          true

        {:disconnect, ^source, _} ->
          true

        {:ingest, %Jarvis.Observation{source_id: ^source}} ->
          true

        {:ingest_batch, rows} when is_list(rows) ->
          Enum.any?(rows, &match?(%Jarvis.Observation{source_id: ^source}, &1))

        _ ->
          false
      end

    not checkout? or match?({^pid, _}, state.checkout_owner)
  end

  defp dispatch_call({:configure_checkout, projects}, {pid, _}, state) do
    case state.checkout_owner do
      {owner, _} when owner != pid ->
        {:reply, {:error, :checkout_owner_exists}, state}

      owner ->
        case World.checkout_grants(state.world, projects, state.clock.()) do
          {:ok, world} ->
            report_checkout_change(world, state, owner, projects)

            owner = owner || {pid, Process.monitor(pid)}
            state = %{state | checkout_owner: owner}

            commit_world_change(world, state)

          error ->
            {:reply, error, state}
        end
    end
  end

  defp dispatch_call({:checkout_frontier, project}, _from, state) do
    reply =
      with :ok <- Policy.enrolled(project, state.world.projects),
           true <- state.storage_ok? || {:error, :store_unavailable} do
        {:ok, state.ledger["checkout_frontiers"][project]}
      end

    {:reply, reply, state}
  end

  defp dispatch_call({:checkout_position, project}, _from, state) do
    reply =
      with :ok <- Policy.enrolled(project, state.world.projects),
           true <- state.storage_ok? || {:error, :store_unavailable} do
        {:ok,
         %{
           "frontier" => state.ledger["checkout_frontiers"][project],
           "progress" => state.ledger["checkout_progress"][project],
           "older" => Jarvis.Core.WorldModel.OlderHistory.position(state.ledger, project),
           "workspace" => state.ledger["checkout_workspace"][project],
           "verification" =>
             Enum.find(state.ledger["work_samples"], fn row ->
               row["project_id"] == project and row["data"]["representation"] == "verification" and
                 row["data"]["commit"] == state.ledger["checkout_frontiers"][project]
             end),
           "investigation" => Jarvis.Core.WorldModel.Investigation.next(state.ledger, project),
           "investigations" => Jarvis.Core.WorldModel.Investigation.status(state.ledger, project),
           "archive" => Jarvis.Core.WorldModel.Archive.counts(state.ledger, project),
           "recovery_bases" => recovery_bases(state, project),
           "reconciliation" => state.ledger["checkout_reconciliations"][project],
           "coverage" => checkout_target_coverage(state, project),
           "backfill" =>
             Knowledge.checkout_backfill(state.ledger, project, state.world.checkout_source)
         }}
      end

    {:reply, reply, state}
  end

  defp dispatch_call({:memory_page, project, opts}, _from, state) do
    reply =
      with :ok <- memory_scope(state, project),
           true <-
             validate_memory_options(opts),
           kind = Keyword.get(opts, :kind, "work"),
           term = Keyword.get(opts, :term, ""),
           before = Keyword.get(opts, :before),
           limit = Keyword.get(opts, :limit, 20),
           true <-
             (kind in ["work", "interpretation"] and is_binary(term) and byte_size(term) <= 128 and
                String.valid?(term) and is_integer(limit) and limit in 1..31 and
                valid_memory_cursor?(before)) || {:error, :invalid_memory_query} do
        memory_page(state, project, kind, term, before, limit)
      end

    {:reply, reply, state}
  end

  defp dispatch_call({:work_evidence, project, id}, _from, state) do
    reply =
      with :ok <- memory_scope(state, project),
           true <- Contract.id?(id) || {:error, :invalid_evidence},
           do: memory_record(state, project, "work", id)

    {:reply, reply, state}
  end

  defp dispatch_call({:work_threads, project}, _from, state) do
    reply =
      with :ok <- memory_scope(state, project),
           {:ok, threads} <- resource_threads(state, project) do
        {:ok,
         %{
           "threads" => threads,
           "investigations" => WorldModel.Investigation.status(state.ledger, project),
           "archive" => WorldModel.Archive.counts(state.ledger, project)
         }}
      end

    {:reply, reply, state}
  end

  defp dispatch_call({:correct_work, project, id, text}, _from, state) do
    with :ok <- memory_scope(state, project),
         true <- (Contract.id?(id) and Contract.text?(text, 512)) || {:error, :invalid_correction},
         {:ok, %{"status" => "accepted"}} <- memory_record(state, project, "interpretation", id) do
      row = %{"project_id" => project, "text" => text, "at_ms" => state.wall.()}
      next = put_in(state.ledger, ["memory_corrections", id], row)
      reply_commit(%{state | work_answers: %{}, work_answer_order: []}, next, :ok)
    else
      {:error, _} = error -> {:reply, error, state}
      _ -> {:reply, {:error, :invalid_correction}, state}
    end
  end

  defp dispatch_call({:ask_work, question, owner}, _from, state) do
    projects = memory_projects(state)

    with :ok <- running(state),
         true <-
           (Contract.text?(question, 1024) and Contract.text?(owner, 128)) ||
             {:error, :invalid_work_question},
         true <- projects != [] || {:error, :checkout_source_not_authorized},
         true <-
           not Enum.any?(state.active, fn {_, entry} -> entry.kind == :work_query end) ||
             {:error, :work_in_progress},
         prior =
           prior_answer(state, owner, projects),
         {:ok, packet} <-
           memory_packet(state, projects, WorkMemory.retrieval_question(question, prior)) do
      id = nonce()
      route = state.routes[state.background_route]

      entry = %{
        kind: :work_query,
        id: id,
        project: hd(projects),
        projects: projects,
        owner: owner,
        scope: memory_fence(state),
        question: question,
        packet: packet,
        route_id: if(route, do: route.id)
      }

      row = %{
        owner: owner,
        projects: projects,
        scope: entry.scope,
        question: question,
        answer: %{"status" => "pending"}
      }

      order = Enum.take([id | state.work_answer_order], 16)

      next = %{
        state
        | work_answers: state.work_answers |> Map.put(id, row) |> Map.take(order),
          work_answer_order: order
      }

      next =
        answer_from_packet(packet, route, state, next, entry, question, prior)

      {:reply, {:ok, id}, next}
    else
      {:error, _} = error -> {:reply, error, state}
      _ -> {:reply, {:error, :work_question_unavailable}, state}
    end
  end

  defp dispatch_call({:work_answer, id, owner}, _from, state) do
    reply =
      case state.work_answers[id] do
        %{owner: ^owner, scope: scope, answer: answer} ->
          if running(state) == :ok and scope == memory_fence(state),
            do: {:ok, answer},
            else: {:error, :context_invalidated}

        _ ->
          {:error, :unknown_work_answer}
      end

    {:reply, reply, state}
  end

  defp dispatch_call({:connect, id}, _from, state) do
    gen = nonce()

    case World.connect(state.world, id, gen, state.clock.()) do
      {:ok, world} -> world_reply(state, world, {:ok, gen})
      error -> {:reply, error, state}
    end
  end

  defp dispatch_call({:disconnect, id, gen}, _from, state),
    do: world_transition(state, World.disconnect(state.world, id, gen, state.clock.()))

  defp dispatch_call({:ingest, obs}, _from, state) do
    now = state.clock.()
    state = expire_sources(state, now)
    ingest_transition(state, [obs], now)
  end

  defp dispatch_call({:ingest_batch, batch}, _from, state)
       when is_list(batch) and length(batch) in 1..32 do
    now = state.clock.()
    state = expire_sources(state, now)

    ingest_transition(state, batch, now)
  end

  defp dispatch_call({:ingest_batch, _}, _from, state),
    do: {:reply, {:error, :invalid_batch}, state}

  defp dispatch_call(:snapshot, _from, state) do
    projection = World.snapshot(state.world)

    {:reply,
     Map.merge(projection, %{
       profile: state.profile,
       storage_ok?: state.storage_ok?,
       durable?: state.store != Jarvis.Store.Memory,
       revision: state.ledger["revision"],
       pending_jobs:
         map_size(state.runs) +
           Enum.count(state.active, fn {_, a} -> a.kind in [:cognition, :world_interpretation] end),
       enabled_capabilities: state.enabled |> MapSet.to_list() |> Enum.sort(),
       routes:
         state.routes |> Map.values() |> Enum.map(&Route.public/1) |> Enum.sort_by(& &1["id"])
     }), state}
  end

  defp dispatch_call({:command, %Command{kind: :project_status} = cmd}, _from, state) do
    case World.command(state.world, cmd) do
      {:ok, status} ->
        {:reply, {:ok, Map.put(status, :recall, recall(state, cmd.project_id))}, state}

      error ->
        {:reply, error, state}
    end
  end

  defp dispatch_call({:command, cmd}, _from, state),
    do: {:reply, World.command(state.world, cmd), state}

  defp dispatch_call({:recall, id}, _from, state) do
    reply = with :ok <- Policy.enrolled(id, state.world.projects), do: {:ok, recall(state, id)}
    {:reply, reply, state}
  end

  defp dispatch_call({:world_model, project, opts}, _from, state) do
    with :ok <- Policy.enrolled(project, state.world.projects),
         {:ok, limit} <- WorldModel.limit(opts) do
      state = state |> expire_sources(state.clock.()) |> refresh_models()

      reply =
        if state.storage_ok? do
          view =
            project_model(limit, state, project)

          {:ok,
           view
           |> Map.put("as_of_ms", state.wall.())
           |> Map.put("ledger_revision", state.ledger["revision"])
           |> Map.put("semantic_revision", state.models[project]["semantic_revision"])}
        else
          {:error, :store_unavailable}
        end

      {:reply, reply, state}
    else
      error -> {:reply, error, state}
    end
  end

  # One project, one committed cut. No change-feed replay is necessary for
  # presentation. A token is a cache validator, never a consent or dispatch grant.
  defp dispatch_call({:host_frame, project, token}, _from, state) do
    if Contract.id?(project) and
         (is_nil(token) or (Contract.id?(token) and byte_size(token) == 64)) do
      state = state |> expire_sources(state.clock.()) |> refresh_models()
      now = state.wall.()

      frame = %{
        "version" => 1,
        "project_id" => project,
        "as_of_ms" => now,
        "mode" => Atom.to_string(state.world.mode),
        "storage_ok" => state.storage_ok?
      }

      reason =
        cond do
          not state.storage_ok? -> "store_unavailable"
          not MapSet.member?(state.world.projects, project) -> "unknown_project"
          state.world.mode == :paused -> "paused"
          true -> nil
        end

      result =
        frame_disposition(reason, frame, state, project, token, now)

      {:reply, {:ok, result}, state}
    else
      {:reply, {:error, :invalid_host_frame}, state}
    end
  end

  defp dispatch_call({:world_changes, cursor}, _from, state)
       when is_integer(cursor) and cursor >= 0 do
    state = state |> expire_sources(state.clock.()) |> refresh_models()

    oldest =
      case List.last(state.changes) do
        nil -> state.change_cursor + 1
        change -> change["cursor"]
      end

    reset = cursor > state.change_cursor or cursor < oldest - 1

    changes =
      if reset,
        do: [],
        else: Enum.filter(state.changes, &(&1["cursor"] > cursor)) |> Enum.reverse()

    reply = %{
      "epoch" => state.change_epoch,
      "cursor" => state.change_cursor,
      "reset_required" => reset,
      "changes" => changes,
      "projects" => Map.new(state.models, fn {id, view} -> {id, view["semantic_revision"]} end),
      "storage_ok" => state.storage_ok?
    }

    {:reply, {:ok, reply}, state}
  end

  defp dispatch_call({:world_changes, _}, _from, state),
    do: {:reply, {:error, :invalid_cursor}, state}

  defp dispatch_call(:world_status, _from, state) do
    active =
      for {_, entry} <- state.active,
          entry.kind == :world_interpretation,
          do: attention_public(entry)

    reply = %{
      "background_route" => state.background_route,
      "pending" => Enum.map(state.attention, &attention_public/1),
      "active" =>
        active ++
          if(state.work_result,
            do: [
              Map.put(
                attention_public(state.work_result.entry),
                "stage",
                "awaiting_source_confirmation"
              )
            ],
            else: []
          ),
      "dropped" => state.attention_dropped,
      "retained_interpretations" => map_size(state.ledger["world_knowledge"]),
      "history_schedules" =>
        state.ledger["history_schedules"]
        |> Map.take(MapSet.to_list(state.world.projects))
        |> Map.new(fn {project, row} -> {project, history_schedule_public(state, row)} end),
      "operation_capacity" => Ledger.operation_capacity(state.ledger),
      "resource_history_capacity" => ResourceHistory.capacity(state.ledger),
      "task_plan_capacity" => %{
        "retained" => map_size(state.ledger["task_plans"]),
        "limit" => 256
      },
      "acquisition_plan_capacity" => %{
        "retained" => map_size(state.ledger["acquisition_plans"]),
        "limit" => 128
      },
      "mode" => Atom.to_string(state.world.mode),
      "storage_ok" => state.storage_ok?
    }

    {:reply, reply, state}
  end

  defp dispatch_call(
         {:prepare_visual_selection, source, generation, project, descriptor},
         _from,
         state
       ) do
    now = state.clock.()
    state = expire_sources(state, now)

    with :ok <- running(state),
         :ok <- VisualSelection.validate(descriptor),
         {:ok, binding} <-
           VisualSelection.binding(state.world, state.ledger, source, generation, project) do
      entry =
        VisualSelection.prepare(nonce(), source, generation, project, descriptor, binding, now)

      selections = Map.put(state.visual_selections, source, entry)
      {:reply, {:ok, entry.public}, schedule(%{state | visual_selections: selections})}
    else
      error -> {:reply, error, state}
    end
  end

  defp dispatch_call({:confirm_visual_selection, source, id, digest}, _from, state) do
    now = state.clock.()
    state = expire_sources(state, now)

    with :ok <- running(state),
         %{public: %{"id" => ^id, "digest" => ^digest}} = entry <-
           state.visual_selections[source],
         true <- VisualSelection.current?(entry, state.world, state.ledger, now) do
      next = %{state | visual_selections: Map.delete(state.visual_selections, source)}
      receipt = Map.put(entry.public, "status", "selection_confirmed")
      {:reply, {:ok, receipt}, schedule(next)}
    else
      {:error, _} = error -> {:reply, error, state}
      _ -> {:reply, {:error, :invalid_visual_selection}, state}
    end
  end

  defp dispatch_call({:discard_visual_selection, source, id}, _from, state) do
    case state.visual_selections[source] do
      %{public: %{"id" => ^id}} ->
        next = %{state | visual_selections: Map.delete(state.visual_selections, source)}
        {:reply, :ok, schedule(next)}

      _ ->
        {:reply, {:error, :invalid_visual_selection}, state}
    end
  end

  defp dispatch_call({:configure_background, route_id}, _from, state) do
    case validate_background_route(state.routes, route_id) do
      :ok ->
        select_background_route(route_id, state)

      error ->
        {:reply, error, state}
    end
  end

  defp dispatch_call({:prepare_world_scan, project, id}, _from, state) do
    reply =
      with :ok <- authorize_project(state, project),
           {:ok, _} <-
             WorldModel.Assistance.propose_scan(
               world_model(state, project),
               if(id == :auto, do: "auto", else: id)
             ),
           {:ok, step} <-
             normalize_step(state, "project.scan", 1, %{"project_id" => project}, project) do
        question = WorldModel.Assistance.scan_question_id(project)

        plan = %{
          kind: :single,
          project: project,
          steps: [step],
          recipe_ref: nil,
          edit: nil,
          world_question: question
        }

        prepare_read(state, id, plan, %{
          kind: :operation,
          project_id: project,
          steps: [step],
          world_question: question
        })
      end

    respond(reply, state)
  end

  defp dispatch_call({:world_scan_proposal, project, id}, _from, state) do
    reply =
      with :ok <- authorize_project(state, project),
           :ok <- availability(state, "project.scan", %{}),
           do: WorldModel.Assistance.propose_scan(world_model(state, project), id)

    {:reply, reply, state}
  end

  defp dispatch_call({:history, project, from, until_ms, opts}, _from, state) do
    reply =
      with :ok <- Policy.enrolled(project, state.world.projects),
           true <- state.storage_ok? || {:error, :store_unavailable},
           {:ok, limit} <- WorldModel.limit(opts),
           true <- History.valid_range?(from, until_ms) || {:error, :invalid_history_range} do
        if state.store == Jarvis.Store.SQLite do
          read_stored_range(state, project, from, until_ms, limit)
        else
          History.project(state.ledger, project, from, until_ms, limit)
        end
      end

    {:reply, reply, state}
  end

  defp dispatch_call({:configure_history_schedule, project, expected, fields}, _from, state) do
    with :ok <- Policy.enrolled(project, state.world.projects),
         true <- state.storage_ok? || {:error, :store_unavailable},
         :ok <- if(is_nil(fields), do: :ok, else: running(state)),
         {:ok, ledger, row} <-
           HistorySchedule.configure(
             state.ledger,
             project,
             expected,
             fields,
             state.routes[state.background_route],
             state.wall.()
           ) do
      reply_commit(state, ledger, {:ok, row})
    else
      error -> {:reply, error, state}
    end
  end

  defp dispatch_call({:history_schedule, project}, _from, state) do
    reply =
      with :ok <- Policy.enrolled(project, state.world.projects),
           true <- state.storage_ok? || {:error, :store_unavailable} do
        {:ok, history_schedule_public(state, state.ledger["history_schedules"][project])}
      end

    {:reply, reply, state}
  end

  defp dispatch_call({:request_history_summary, project, from, until_ms}, _from, state) do
    with :ok <- authorize_project(state, project),
         true <- not is_nil(state.background_route) || {:error, :background_disabled},
         {:ok, context} <- History.summary_context(state.ledger, project, from, until_ms) do
      case state.ledger["world_knowledge"][context["id"]] do
        nil -> start_history_summary(state, context)
        record -> {:reply, {:ok, Knowledge.public_record(state.ledger, record)}, state}
      end
    else
      error -> {:reply, error, state}
    end
  end

  defp dispatch_call({:history_summary, project, id}, _from, state) do
    reply =
      with :ok <- Policy.enrolled(project, state.world.projects),
           true <- state.storage_ok? || {:error, :store_unavailable},
           %{"project_id" => ^project, "context" => %{"purpose" => "summarize_history"}} = record <-
             state.ledger["world_knowledge"][id] do
        {:ok, Knowledge.public_record(state.ledger, record)}
      else
        {:error, _} = error -> error
        _ -> {:error, :unknown_history_summary}
      end

    {:reply, reply, state}
  end

  defp dispatch_call({:history_summaries, project, opts}, _from, state) do
    reply =
      with :ok <- Policy.enrolled(project, state.world.projects),
           true <- state.storage_ok? || {:error, :store_unavailable},
           {:ok, limit} <- WorldModel.limit(opts) do
        {:ok, Knowledge.history_records(state.ledger, project, limit)}
      end

    {:reply, reply, state}
  end

  defp dispatch_call({:activity_coverage, project, from, until_ms}, _from, state) do
    reply =
      with :ok <- Policy.enrolled(project, state.world.projects),
           true <- state.storage_ok? || {:error, :store_unavailable} do
        History.activity_coverage(state.ledger, project, from, until_ms)
      end

    {:reply, reply, state}
  end

  defp dispatch_call(
         {:prepare_question_read, project, question, revision, resource, operation},
         _from,
         state
       ) do
    reply =
      with :ok <- authorize_project(state, project),
           {:ok, ref} <- Acquisition.bind(state.ledger, project, question, revision),
           {:ok, args} <- Resources.arguments(state.ledger, project, resource),
           {:ok, step} <- normalize_step(state, "resource.read", 1, args, project) do
        plan = %{
          kind: :single,
          project: project,
          steps: [step],
          recipe_ref: nil,
          edit: nil,
          question_ref: ref
        }

        prepare_read(state, operation, plan, %{
          kind: :operation,
          project_id: project,
          steps: [step],
          question_ref: ref
        })
      end

    respond(reply, state)
  end

  defp dispatch_call({:revise_task_plan, project, task, revision, fields}, _from, state) do
    with :ok <- Policy.enrolled(project, state.world.projects),
         true <- state.storage_ok? || {:error, :store_unavailable},
         {:ok, ledger, row} <-
           Planning.revise(state.ledger, project, task, revision, fields, state.wall.()) do
      reply_commit(state, ledger, {:ok, row})
    else
      error -> {:reply, error, state}
    end
  end

  defp dispatch_call({:task_resume, project, task}, _from, state) do
    reply =
      with :ok <- Policy.enrolled(project, state.world.projects),
           true <- state.storage_ok? || {:error, :store_unavailable} do
        Resumption.project(state.ledger, project, task)
      end

    {:reply, reply, state}
  end

  defp dispatch_call({:task_questions, project, task}, _from, state) do
    reply =
      with :ok <- Policy.enrolled(project, state.world.projects),
           true <- state.storage_ok? || {:error, :store_unavailable} do
        TaskQuestions.project(state.ledger, project, task)
      end

    {:reply, reply, state}
  end

  defp dispatch_call({:task_steps, project, task}, _from, state) do
    reply =
      with :ok <- Policy.enrolled(project, state.world.projects),
           true <- state.storage_ok? || {:error, :store_unavailable} do
        TaskSteps.project(state.ledger, project, task)
      end

    {:reply, reply, state}
  end

  # Bind the review request to the same committed cut used for presentation.
  # The ordinary preview and task-step guard remain the dispatch authority.
  defp dispatch_call({:prepare_frame_step, project, token, task, id, operation}, from, state) do
    state = state |> expire_sources(state.clock.()) |> refresh_models()

    with :ok <- authorize_project(state, project),
         true <- (Contract.id?(token) and byte_size(token) == 64) || {:error, :invalid_host_frame},
         %{} = view <- state.models[project],
         true <- frame_token(state, project, view) == token || {:error, :stale_host_frame},
         %{"task_id" => ^task, "steps" => steps} <- view["task_steps"],
         true <- Enum.any?(steps, &(&1["id"] == id and &1["can_prepare_review"])) do
      dispatch_call({:prepare_task_step, project, task, id, operation}, from, state)
    else
      {:error, _} = error -> {:reply, error, state}
      _ -> {:reply, {:error, :task_step_not_reviewable}, state}
    end
  end

  defp dispatch_call({:prepare_task_step, project, task, id, operation}, _from, state) do
    reply =
      with :ok <- authorize_project(state, project),
           {:ok, task_ref, row} <- TaskSteps.bind(state.ledger, project, task, id),
           {:ok, step} <- normalize_step(state, "resource.read", 1, row["arguments"], project) do
        plan = %{
          kind: :single,
          project: project,
          steps: [step],
          recipe_ref: nil,
          edit: nil,
          question_ref: row["question_ref"],
          task_step_ref: task_ref
        }

        prepare_read(state, operation, plan, %{
          kind: :operation,
          project_id: project,
          steps: [step],
          question_ref: row["question_ref"],
          task_step_ref: task_ref
        })
      end

    respond(reply, state)
  end

  defp dispatch_call({:task_plans, project}, _from, state) do
    with :ok <- Policy.enrolled(project, state.world.projects),
         true <- state.storage_ok? || {:error, :store_unavailable} do
      {:reply, {:ok, Planning.view(state.ledger, project, 256)}, state}
    else
      error -> {:reply, error, state}
    end
  end

  defp dispatch_call(
         {:plan_question_read, project, question, revision, resource, resource_revision},
         _from,
         state
       ) do
    with :ok <- Policy.enrolled(project, state.world.projects),
         true <- state.storage_ok? || {:error, :store_unavailable},
         {:ok, ledger, row} <-
           Acquisition.plan(
             state.ledger,
             project,
             question,
             revision,
             resource,
             resource_revision,
             state.wall.()
           ) do
      reply_commit(state, ledger, {:ok, row})
    else
      error -> {:reply, error, state}
    end
  end

  defp dispatch_call({:discard_read_plan, project, id}, _from, state) do
    with :ok <- Policy.enrolled(project, state.world.projects),
         true <- state.storage_ok? || {:error, :store_unavailable},
         {:ok, ledger} <- Acquisition.discard_plan(state.ledger, project, id) do
      reply_commit(state, ledger, :ok)
    else
      error -> {:reply, error, state}
    end
  end

  defp dispatch_call({:prepare_planned_read, project, id, operation}, from, state) do
    with :ok <- authorize_project(state, project),
         {:ok, row} <- Acquisition.fetch_plan(state.ledger, project, id) do
      ref = row["question_ref"]

      dispatch_call(
        {:prepare_question_read, project, ref["id"], ref["revision"],
         row["arguments"]["resource_id"], operation},
        from,
        state
      )
    else
      error -> {:reply, error, state}
    end
  end

  defp dispatch_call({:resources, project}, _from, state) do
    reply =
      with :ok <- Policy.enrolled(project, state.world.projects),
           true <- state.storage_ok? || {:error, :store_unavailable} do
        {:ok, Resources.view(state.ledger, project)}
      end

    {:reply, reply, state}
  end

  defp dispatch_call({:resource_command, project, command}, _from, state) do
    with :ok <- Policy.enrolled(project, state.world.projects),
         true <- state.storage_ok? || {:error, :store_unavailable},
         true <-
           (not match?({:forget, _}, command) or state.world.mode == :paused) ||
             {:error, :pause_required},
         :ok <- resource_policy(state, command),
         {:ok, ledger, value} <- resource_command(state.ledger, project, command, state.wall.()) do
      # Any revision change invalidates pending approvals for that resource at
      # confirmation. A stale in-flight read is rejected at settlement.
      next =
        if match?({:forget, _}, command),
          do: %{state | previews: %{}, results: %{}, result_order: []},
          else: state

      reply_commit(next, ledger, {:ok, value})
    else
      error -> {:reply, error, state}
    end
  end

  defp dispatch_call({:prepare_resource_read, project, resource, operation}, _from, state) do
    reply =
      with :ok <- authorize_project(state, project),
           {:ok, args} <- Resources.arguments(state.ledger, project, resource),
           {:ok, step} <- normalize_step(state, "resource.read", 1, args, project) do
        plan = %{kind: :single, project: project, steps: [step], recipe_ref: nil, edit: nil}

        prepare_read(state, operation, plan, %{
          kind: :operation,
          project_id: project,
          steps: [step]
        })
      end

    respond(reply, state)
  end

  defp dispatch_call({:revise_model_question, project, id, revision, fields}, _from, state) do
    with :ok <- Policy.enrolled(project, state.world.projects),
         true <- state.storage_ok? || {:error, :store_unavailable},
         {:ok, ledger, value} <-
           Knowledge.revise_question(state.ledger, project, id, revision, fields, state.wall.()) do
      reply_commit(state, ledger, {:ok, value})
    else
      error -> {:reply, error, state}
    end
  end

  defp dispatch_call({:intent, project}, _from, state) do
    with :ok <- Policy.enrolled(project, state.world.projects),
         true <- state.storage_ok? || {:error, :store_unavailable} do
      {:reply, {:ok, Intent.view(state.ledger, project)}, state}
    else
      error -> {:reply, error, state}
    end
  end

  defp dispatch_call({:intent_command, project, command}, _from, state) do
    state = expire_sources(state, state.clock.())

    with :ok <- Policy.enrolled(project, state.world.projects),
         true <- state.storage_ok? || {:error, :store_unavailable},
         true <-
           (not match?({:forget, _, _}, command) or state.world.mode == :paused) ||
             {:error, :pause_required},
         {:ok, ledger, value} <- Intent.apply(state.ledger, project, command, state.wall.()) do
      ledger =
        case command do
          {:forget, "questions", id} -> Acquisition.forget_user_question(ledger, project, id)
          _ -> ledger
        end

      # Task selection and changes to its frozen text/revision are atomic with
      # the old interval closure. No interval is retroactively re-attributed.
      commit_intent_change(state, project, ledger, value)
    else
      error -> {:reply, error, state}
    end
  end

  defp dispatch_call({:activity_history, project}, _from, state) do
    reply =
      with :ok <- Policy.enrolled(project, state.world.projects) do
        {:ok,
         state.ledger["episodes"]
         |> Enum.filter(&(&1["project_id"] == project))
         |> Enum.sort_by(& &1["ended_at_ms"], :desc)}
      end

    {:reply, reply, state}
  end

  defp dispatch_call({:review_history, project}, _from, state) do
    reply =
      with :ok <- Policy.enrolled(project, state.world.projects),
           do: {:ok, Review.history(state.ledger["review_sessions"], project)}

    {:reply, reply, state}
  end

  defp dispatch_call({:review_card, project}, _from, state) do
    reply =
      with :ok <- Policy.enrolled(project, state.world.projects),
           do: {:ok, review_card(state, project)}

    {:reply, reply, state}
  end

  defp dispatch_call({:review, project, route, kind, note}, _from, state) do
    case admit_review(state, project, route, kind, note) do
      {:ok, value, next} -> {:reply, {:ok, value}, schedule(next)}
      {:error, reason, next} -> {:reply, {:error, reason}, next}
      error -> {:reply, error, state}
    end
  end

  defp dispatch_call({:review_checkpoint, id, project, revision, text}, _from, state) do
    reply =
      case Ledger.job(state.ledger, id) do
        %{} = existing ->
          if Policy.enrolled(project, state.world.projects) == :ok and
               existing["project_id"] == project and existing["type"] == "checkpoint.save" and
               existing["review_revision"] == revision and
               existing["review_text_digest"] == Contract.digest(text) do
            {:ok, %{already_submitted: true, job: existing}, state}
          else
            {:error, :operation_conflict}
          end

        nil ->
          with :ok <- authorize_project(state, project),
               %{"revision" => ^revision, "scope" => scope} when not is_nil(scope) <-
                 review_card(state, project),
               true <-
                 review_source_live?(state, scope["source_id"], project) ||
                   {:error, :source_not_live},
               {:ok, step} <-
                 normalize_step(
                   state,
                   "checkpoint.save",
                   1,
                   %{
                     "project_id" => project,
                     "text" => text
                   },
                   project
                 ) do
            plan = %{
              kind: :single,
              project: project,
              steps: [step],
              recipe_ref: nil,
              edit: nil,
              review_ref: revision,
              review_scope: scope
            }

            prepare(state, id, plan, %{
              kind: :operation,
              project_id: project,
              steps: [step],
              review_scope: scope,
              review_revision: revision
            })
          else
            {:error, _} = error -> error
            _ -> {:error, :review_changed}
          end
      end

    respond(reply, state)
  end

  defp dispatch_call({:forget_session, project, id}, _from, state) do
    with :ok <- Policy.enrolled(project, state.world.projects),
         %{"project_id" => ^project, "phase" => "closed"} = row <-
           state.ledger["review_sessions"][id] do
      ids =
        for {job_id, job} <- state.ledger["jobs"],
            get_in(job, ["scope", "session_id"]) == id,
            do: job_id

      state =
        cancel_related_jobs(ids, state)

      ledger =
        state.ledger
        |> update_in(["review_sessions"], &Map.delete(&1, id))
        |> update_in(
          ["episodes"],
          &Enum.reject(&1, fn episode ->
            episode["project_id"] == project and episode["source_id"] == row["source_id"] and
              episode["started_at_ms"] >= row["started_at_ms"] and
              episode["ended_at_ms"] <= row["ended_at_ms"]
          end)
        )
        |> update_in(["jobs"], fn jobs ->
          cancel_jobs(ids, jobs)
        end)

      world = %{
        state.world
        | episodes:
            Enum.reject(state.world.episodes, fn episode ->
              episode.project_id == project and episode.source_id == row["source_id"] and
                state.anchor_wall + episode.started_at_ms - state.anchor_mono >=
                  row["started_at_ms"] and
                state.anchor_wall + episode.ended_at_ms - state.anchor_mono <= row["ended_at_ms"]
            end)
      }

      next = %{
        state
        | world: world,
          previews: %{},
          results: Map.drop(state.results, ids),
          result_order: state.result_order -- ids,
          review_candidates: Map.reject(state.review_candidates, fn {_, value} -> value == id end)
      }

      reply_commit(next, ledger, :ok)
    else
      {:error, _} = error -> {:reply, error, state}
      _ -> {:reply, {:error, :unknown_or_open_session}, state}
    end
  end

  defp dispatch_call({:enroll, id}, _from, state) do
    # Enrollment changes the project catalog without resuming activity or jobs.
    with true <- state.storage_ok? || {:error, :store_unavailable},
         true <- Contract.id?(id) || {:error, :invalid_project},
         true <-
           (MapSet.member?(state.world.projects, id) or MapSet.size(state.world.projects) < 256) ||
             {:error, :project_limit} do
      world = %{state.world | projects: MapSet.put(state.world.projects, id)}
      reply_commit(%{state | world: world}, Ledger.enroll(state.ledger, id), :ok)
    else
      error -> {:reply, error, state}
    end
  end

  defp dispatch_call({:prepare, id, capability, version, args}, _from, state) do
    reply =
      with true <- (is_map(args) and not is_struct(args)) || {:error, :invalid_arguments},
           project = args["project_id"],
           :ok <- authorize_project(state, project),
           :ok <- Capability.validate(capability, version, args, project),
           {:ok, step} <- normalize_step(state, capability, version, args, project) do
        plan = %{kind: :single, project: project, steps: [step], recipe_ref: nil, edit: nil}
        prepare(state, id, plan, %{kind: :operation, project_id: project, steps: [step]})
      end

    respond(reply, state)
  end

  defp dispatch_call({:prepare_edit, id, workflow_id, expected, recipe}, _from, state) do
    reply =
      with %{"project_id" => project, "revision" => ^expected} <-
             state.ledger["workflows"][workflow_id],
           :ok <- authorize_project(state, project),
           {:ok, normalized} <- Workflow.validate(recipe, project),
           :ok <- availability(state, "workflow.draft", %{}) do
        step = %{
          "capability" => "workflow.draft",
          "version" => 1,
          "args" => %{"project_id" => project, "recipe" => normalized}
        }

        plan = %{
          kind: :single,
          project: project,
          steps: [step],
          recipe_ref: nil,
          edit: {workflow_id, expected}
        }

        prepare(state, id, plan, %{
          kind: :workflow_edit,
          project_id: project,
          workflow_id: workflow_id,
          revision: expected,
          steps: [step]
        })
      else
        {:error, _} = error -> error
        _ -> {:error, :workflow_revision_changed}
      end

    respond(reply, state)
  end

  defp dispatch_call({:prepare_workflow, id, workflow_id, revision}, _from, state) do
    reply =
      with %{"project_id" => project, "revision" => ^revision, "recipe" => recipe} <-
             state.ledger["workflows"][workflow_id],
           :ok <- authorize_project(state, project),
           {:ok, normalized} <- Workflow.validate(Map.take(recipe, ~w(title steps)), project),
           :ok <- validate_steps(state, normalized["steps"], project) do
        plan = %{
          kind: :workflow,
          project: project,
          steps: normalized["steps"],
          recipe_ref: {workflow_id, revision},
          edit: nil
        }

        prepare(state, id, plan, %{
          kind: :workflow_run,
          project_id: project,
          workflow_id: workflow_id,
          revision: revision,
          steps: plan.steps
        })
      else
        {:error, _} = error -> error
        _ -> {:error, :workflow_revision_changed}
      end

    respond(reply, state)
  end

  defp dispatch_call({:simulate_workflow, project, recipe}, _from, state) do
    reply =
      with :ok <- Policy.enrolled(project, state.world.projects),
           {:ok, normalized} <- Workflow.validate(recipe, project) do
        {:ok,
         %{
           status: :simulated,
           steps: Enum.map(normalized["steps"], &Map.put(&1, "outcome", "not_executed"))
         }}
      end

    {:reply, reply, state}
  end

  defp dispatch_call({:scan, id, project}, _from, state) do
    reply =
      with :ok <- authorize_project(state, project),
           true <- state.auto_scan? || {:error, :approval_required},
           {:ok, step} <-
             normalize_step(state, "project.scan", 1, %{"project_id" => project}, project) do
        plan = %{kind: :single, project: project, steps: [step], recipe_ref: nil, edit: nil}
        prepare(state, id, plan, %{kind: :operation, project_id: project, steps: [step]})
      end

    # This call is an explicit host-authorized read-only scan, not a model action.
    case reply do
      {:ok, %{digest: digest}, next} -> respond(confirm(next, id, digest), next)
      other -> respond(other, state)
    end
  end

  defp dispatch_call({:cognition, %Request{} = req, mode}, _from, state) do
    state = if req.kind == :brief_world, do: expire_sources(state, state.clock.()), else: state

    reply =
      with :ok <- authorize_project(state, req.project_id),
           :ok <- Request.validate(req),
           {:ok, route} <- select_route(state, req.route),
           true <-
             (mode == :preview or route.mode in [:local, :test]) ||
               {:error, :disclosure_approval_required},
           {:ok, preview, context_digest} <-
             Cognition.prepare(
               req,
               route,
               cognition_projection(state, req),
               cognitive_catalog(state)
             ) do
        plan = %{
          kind: :cognition,
          project: req.project_id,
          request: req,
          route_id: route.id,
          context_digest: context_digest,
          preview: preview
        }

        prepare(state, req.id, plan, %{
          kind: :cognition,
          project_id: req.project_id,
          request: preview
        })
      end

    case {mode, reply} do
      {:submit, {:ok, %{digest: digest}, next}} -> respond(confirm(next, req.id, digest), next)
      {_, other} -> respond(other, state)
    end
  end

  defp dispatch_call({:cognition, _, _}, _from, state),
    do: {:reply, {:error, :invalid_cognitive_request}, state}

  defp dispatch_call({:confirm, id, digest}, _from, state),
    do: respond(confirm(state, id, digest), state)

  defp dispatch_call({:deny, id}, _from, state),
    do: {:reply, :ok, %{state | previews: Map.delete(state.previews, id)}}

  defp dispatch_call({:job, id}, _from, state) do
    job = Ledger.job(state.ledger, id)

    reply =
      if job && MapSet.member?(state.world.projects, job["project_id"]),
        do: {:ok, %{job: job, receipt: state.ledger["receipts"][id], result: state.results[id]}},
        else: {:error, :unknown_job}

    {:reply, reply, state}
  end

  defp dispatch_call({:list, collection, project}, _from, state)
       when collection in ["jobs", "workflows", "checkpoints", "reminders"] do
    reply =
      with :ok <- Policy.enrolled(project, state.world.projects) do
        {:ok,
         state.ledger[collection]
         |> Map.values()
         |> Enum.filter(&(&1["project_id"] == project))
         |> Enum.sort_by(& &1["id"])}
      end

    {:reply, reply, state}
  end

  defp dispatch_call(:outbox, _from, state) do
    reply =
      with :ok <- running(state),
           true <-
             MapSet.member?(state.enabled, "notification.show") || {:error, :capability_disabled} do
        events =
          state.ledger["outbox"]
          |> Map.values()
          |> Enum.filter(fn event ->
            reminder = state.ledger["reminders"][event["id"]]

            (event["delivery"] != "displayed" and reminder) &&
              MapSet.member?(state.world.projects, reminder["project_id"])
          end)
          # A tray may accept transport without ever confirming display. Do not
          # let those outstanding receipts monopolize the bounded pull window.
          |> Enum.sort_by(&{&1["delivery"] != "pending", &1["id"]})
          |> Enum.take(100)

        {:ok, events}
      end

    {:reply, reply, state}
  end

  defp dispatch_call({:ack, id, delivery}, _from, state) do
    reminder = state.ledger["reminders"][id]

    result =
      if reminder && MapSet.member?(state.world.projects, reminder["project_id"]),
        do: Ledger.ack(state.ledger, id, delivery, state.wall.()),
        else: {:error, :unknown_notification}

    case result do
      {:ok, ledger} -> reply_commit(state, ledger, :ok)
      error -> {:reply, error, state}
    end
  end

  defp dispatch_call({:delete, collection, id}, _from, state)
       when collection in ["checkpoints", "reminders", "workflows"] do
    record = state.ledger[collection][id]

    cond do
      is_nil(record) ->
        {:reply, {:error, :unknown_record}, state}

      not MapSet.member?(state.world.projects, record["project_id"]) ->
        {:reply, {:error, :unknown_project}, state}

      map_size(state.runs) > 0 or map_size(state.active) > 0 ->
        {:reply, {:error, :work_in_progress}, state}

      true ->
        ledger = update_in(state.ledger, [collection], &Map.delete(&1, id))

        ledger =
          if collection == "reminders",
            do: update_in(ledger, ["outbox"], &Map.delete(&1, id)),
            else: ledger

        reply_commit(%{state | previews: %{}, results: %{}, result_order: []}, ledger, :ok)
    end
  end

  defp dispatch_call({:clear_history, project}, _from, state) do
    state = %{state | work_answers: %{}, work_answer_order: []}

    with :ok <- Policy.enrolled(project, state.world.projects),
         true <- state.world.mode == :paused || {:error, :pause_required} do
      state = invalidate_reviews(state, Map.keys(state.world.streams))

      ledger =
        update_in(
          state.ledger,
          ["episodes"],
          &Enum.reject(&1, fn episode -> episode["project_id"] == project end)
        )

      ledger =
        ledger
        |> forget_review_records(project)
        |> Knowledge.forget(project)
        |> Resources.clear_history(project)
        |> ResourceHistory.clear(project)
        |> Acquisition.clear(project)
        |> HistorySchedule.clear(project)
        |> put_in(["checkout_older", project], Jarvis.Core.WorldModel.OlderHistory.forgotten())

      # Explicit forgetting also skips the remainder of a partially admitted
      # commit, so already forgotten pages cannot be immediately replayed.
      revision =
        get_in(state.ledger, ["checkout_progress", project, "commit"]) ||
          state.ledger["checkout_frontiers"][project]

      ledger =
        if is_nil(revision),
          do: ledger,
          else: put_in(ledger, ["checkout_frontiers", project], revision)

      world = %{
        state.world
        | episodes: Enum.reject(state.world.episodes, &(&1.project_id == project))
      }

      reply_commit(
        %{state | world: world, previews: %{}, results: %{}, result_order: []},
        ledger,
        :ok
      )
    else
      error -> {:reply, error, state}
    end
  end

  defp dispatch_call({:forget_project, project}, _from, state) do
    state = %{state | work_answers: %{}, work_answer_order: []}

    with :ok <- Policy.enrolled(project, state.world.projects),
         true <- state.world.mode == :paused || {:error, :pause_required},
         true <-
           (map_size(state.runs) == 0 and map_size(state.active) == 0) ||
             {:error, :work_in_progress} do
      ids = for {id, row} <- state.ledger["reminders"], row["project_id"] == project, do: id

      ledger =
        Enum.reduce(~w(checkpoints reminders workflows), state.ledger, fn collection, acc ->
          remove_project_records(acc, collection, project)
        end)

      ledger =
        ledger
        |> update_in(["outbox"], &Map.drop(&1, ids))
        |> update_in(["projects"], &Map.delete(&1, project))
        |> update_in(["episodes"], &Enum.reject(&1, fn e -> e["project_id"] == project end))
        |> forget_review_records(project)
        |> Knowledge.forget(project)
        |> Intent.forget(project)
        |> Resources.forget_project(project)
        |> HistorySchedule.clear(project)
        |> update_in(["jobs"], fn jobs ->
          retire_project_jobs(jobs, project)
        end)

      world = World.pause(state.world, state.clock.())

      world = %{
        world
        | projects: MapSet.delete(world.projects, project),
          episodes: Enum.reject(world.episodes, &(&1.project_id == project))
      }

      reply_commit(
        %{state | world: world, previews: %{}, results: %{}, result_order: [], session: nonce()},
        ledger,
        :ok
      )
    else
      error -> {:reply, error, state}
    end
  end

  defp dispatch_call({:reconcile_scan, id, facts, observed_at}, _from, state) do
    reply =
      with %{
             "status" => "uncertain",
             "type" => "project.scan",
             "project_id" => project,
             "created_at_ms" => created
           } <- Ledger.job(state.ledger, id),
           :ok <- Policy.enrolled(project, state.world.projects),
           true <-
             (Contract.utc_ms?(observed_at) and observed_at >= created and
                observed_at <= state.wall.()) || {:error, :invalid_scan_time},
           true <-
             (get_in(state.ledger, ["projects", project, "scan", "scanned_at_ms"]) || 0) <=
               observed_at || {:error, :stale_scan},
           {:ok, ledger} <- Ledger.scan(state.ledger, project, facts, observed_at) do
        {:commit, Ledger.settle(ledger, id, "verified", state.wall.())}
      else
        {:error, _} = error -> error
        _ -> {:error, :not_reconcilable}
      end

    case reply do
      {:commit, ledger} -> reply_commit(state, ledger, :ok)
      error -> {:reply, error, state}
    end
  end

  defp dispatch_call({:cancel, id}, _from, state) do
    case cancel_job(state, id) do
      {:ok, next} -> {:reply, :ok, schedule(start_pending_review(next))}
      {:error, next} -> {:reply, {:error, :store_write_failed}, next}
      :unknown -> {:reply, {:error, :unknown_job}, state}
    end
  end

  defp dispatch_call(:pause, _from, state) do
    world = World.pause(state.world, state.clock.())

    state =
      case update_world(state, world) do
        {:ok, next} -> next
        {:error, next} -> next
      end

    state = invalidate_reviews(state, Map.keys(state.world.streams))

    ids =
      Map.keys(state.runs) ++
        for {_, entry} <- state.active, entry.kind == :cognition, do: entry.id

    state =
      Enum.reduce(
        ids,
        %{state | previews: %{}, results: %{}, result_order: [], session: nonce()},
        fn id, acc ->
          case cancel_job(acc, id) do
            {_, next} -> next
            :unknown -> acc
          end
        end
      )

    {:reply, :ok, schedule(state)}
  end

  defp dispatch_call(:resume, _from, %{storage_ok?: true, world: %{mode: :running}} = state),
    do: {:reply, :ok, state}

  defp dispatch_call(:resume, _from, %{storage_ok?: true} = state) do
    {:reply, :ok,
     schedule(%{state | world: World.resume(state.world), session: nonce(), previews: %{}})}
  end

  defp dispatch_call(:resume, _from, state), do: {:reply, {:error, :store_unavailable}, state}
  defp dispatch_call(:tick, _from, state), do: {:reply, :ok, state |> maintenance() |> schedule()}
  defp dispatch_call(_, _from, state), do: {:reply, {:error, :unknown_request}, state}

  @impl true
  def handle_info({:EXIT, pid, reason}, %{workers: pid} = state) do
    # Trapping exits must not leave the runtime alive without its task supervisor.
    {:stop, reason, state}
  end

  def handle_info({:EXIT, _pid, :normal}, state), do: {:noreply, state}
  def handle_info({:EXIT, _pid, reason}, state), do: {:stop, reason, state}

  def handle_info(message, state) do
    {:noreply, next} = dispatch_info(message, state)
    {:noreply, after_transition(state, next)}
  end

  defp dispatch_info({:advance, id}, state), do: {:noreply, advance(state, id)}

  defp dispatch_info({:tick, token}, %{tick: {_, token}} = state),
    do: {:noreply, state |> Map.put(:tick, nil) |> maintenance() |> schedule()}

  defp dispatch_info({:tick, _}, state), do: {:noreply, state}

  defp dispatch_info({ref, result}, state) when is_reference(ref) do
    case Map.pop(state.active, ref) do
      {nil, _} ->
        {:noreply, state}

      {entry, active} ->
        Process.demonitor(ref, [:flush])
        Process.cancel_timer(entry.timer)
        state = %{state | active: active}

        result =
          if state.clock.() >= entry.deadline, do: {:error, :deadline_elapsed}, else: result

        if entry.kind != :world_interpretation do
          Trace.emit(
            :worker_finished,
            Map.merge(
              worker_trace(entry),
              Map.merge(Trace.outcome(result), %{stage: :task_return})
            )
          )
        end

        {:noreply, defer_work_result(state, entry, result)}
    end
  end

  defp dispatch_info({:DOWN, ref, :process, pid, _}, %{checkout_owner: {pid, ref}} = state) do
    Trace.emit(:checkout_authority, %{component: :runtime, status: :revoked, reason: :owner_down})
    {:ok, world} = World.checkout_grants(state.world, [], state.clock.())
    {_, next} = update_world(%{state | checkout_owner: nil}, world)
    {:noreply, next}
  end

  defp dispatch_info({:DOWN, ref, :process, _pid, _reason}, state),
    do: {:noreply, fail_worker(state, ref, :worker_failed)}

  defp dispatch_info({:deadline, ref}, state),
    do: {:noreply, fail_worker(state, ref, :deadline_elapsed)}

  defp dispatch_info(_, state), do: {:noreply, state}

  defp defer_work_result(
         %{world: %{checkout_source: source}} = state,
         %{binding: {source, _, _}} = entry,
         result
       )
       when not is_nil(source),
       do: settle_worker(state, entry, result)

  defp defer_work_result(
         state,
         %{
           kind: :world_interpretation,
           context: %{"purpose" => "interpret_work"},
           binding: {source, _, _}
         } = entry,
         {:ok, _} = result
       ) do
    if attention_current?(state, entry) do
      :telemetry.execute([:jarvis, :interpretation, :awaiting_confirmation], %{}, %{
        instance: self()
      })

      # Require an observation admitted AFTER the model returned. A native
      # pause/disconnect before that confirmation cannot accept late output.
      %{
        state
        | work_result: %{
            entry: entry,
            result: result,
            sequence: state.world.streams[source].last_sequence
          }
      }
    else
      settle_worker(state, entry, result)
    end
  end

  defp defer_work_result(state, entry, result), do: settle_worker(state, entry, result)

  defp settle_pending_work(%{work_result: nil} = state), do: state

  defp settle_pending_work(%{work_result: pending} = state) do
    entry = pending.entry
    {source, _, _} = entry.binding

    cond do
      not attention_current?(state, entry) ->
        settle_worker(%{state | work_result: nil}, entry, {:error, :context_invalidated})

      state.clock.() >= entry.deadline ->
        settle_worker(%{state | work_result: nil}, entry, {:error, :deadline_elapsed})

      state.world.streams[source].last_sequence > pending.sequence ->
        settle_worker(%{state | work_result: nil}, entry, pending.result)

      true ->
        state
    end
  end

  @impl true
  defdelegate format_status(status), to: Jarvis.Diagnostics, as: :redact_status

  @impl true
  def terminate(reason, state) do
    Trace.emit(:runtime_stopped, %{
      component: :runtime,
      reason: reason,
      revision: state.ledger["revision"]
    })

    Enum.each(state.active, fn {_, entry} -> Process.exit(entry.task.pid, :kill) end)
    state.store.close(state.store_ref)
    :ok
  end

  defp resource_policy(state, {:observe, _, _}), do: running(state)
  defp resource_policy(_, _), do: :ok

  defp resource_command(ledger, project, {:enroll, id, kind, label, revision}, now),
    do: Resources.enroll(ledger, project, id, kind, label, revision, now)

  defp resource_command(ledger, project, {:observe, id, revision}, now),
    do: Resources.observe(ledger, project, id, revision, now)

  defp resource_command(ledger, project, {:forget, id}, _),
    do: Resources.forget(ledger, project, id)

  defp resource_command(_, _, _, _), do: {:error, :invalid_resource_command}

  # Admission and confirmation ------------------------------------------------
  defp frame_token(state, project, view),
    do: Contract.digest({:host_frame_v1, state.session, project, view["semantic_revision"]})

  defp resource_threads(state, project) do
    workspace = state.ledger["checkout_workspace"][project]

    if state.store == Jarvis.Store.SQLite,
      do:
        Jarvis.Store.SQLite.resource_threads(
          state.store_ref,
          state.ledger["revision"],
          project,
          workspace
        ),
      else: {:ok, WorkMemory.threads(WorkMemory.hot(state.ledger, project, "work"), workspace)}
  end

  defp memory_projects(state),
    do:
      state.world.checkout_grants
      |> MapSet.to_list()
      |> Enum.filter(&MapSet.member?(state.world.projects, &1))
      |> Enum.sort()

  defp memory_scope(state, project) do
    with :ok <- running(state),
         :ok <- Policy.enrolled(project, state.world.projects),
         true <- project in memory_projects(state) || {:error, :checkout_source_not_authorized},
         do: :ok
  end

  defp memory_fence(state),
    do:
      {state.session, state.checkout_owner, memory_projects(state), state.background_route,
       Contract.digest(state.ledger["memory_corrections"]),
       Contract.digest(
         state.ledger["checkout_older"]
         |> Map.filter(fn {_, row} -> row["state"] == "forgotten" end)
       )}

  defp valid_memory_cursor?(nil), do: true
  defp valid_memory_cursor?({at, id}), do: Contract.utc_ms?(at) and Contract.id?(id)
  defp valid_memory_cursor?(_), do: false

  defp memory_record(state, project, kind, id) do
    case Enum.find(WorkMemory.hot(state.ledger, project, kind), &(&1["id"] == id)) do
      nil when state.store == Jarvis.Store.SQLite ->
        case Jarvis.Store.SQLite.cold_record(
               state.store_ref,
               state.ledger["revision"],
               project,
               kind,
               id
             ) do
          {:ok, row} -> {:ok, row}
          _ -> {:error, :unknown_evidence}
        end

      nil ->
        {:error, :unknown_evidence}

      row ->
        {:ok, row}
    end
  end

  defp memory_page(state, project, kind, term, before, limit) do
    hot = WorkMemory.hot(state.ledger, project, kind)

    cold =
      if state.store == Jarvis.Store.SQLite and
           WorldModel.Archive.counts(state.ledger, project)[kind] > 0 do
        Jarvis.Store.SQLite.cold_search(
          state.store_ref,
          state.ledger["revision"],
          project,
          kind,
          term,
          before,
          limit + 1
        )
      else
        {:ok, []}
      end

    with {:ok, cold} <- cold do
      page = WorkMemory.page(kind, hot, cold, term, before, limit)

      if kind == "interpretation" do
        {:ok,
         Map.update!(page, "records", fn rows ->
           Enum.map(
             rows,
             &Map.put(&1, "user_correction", state.ledger["memory_corrections"][&1["id"]])
           )
         end)}
      else
        {:ok, page}
      end
    end
  end

  defp memory_packet(state, projects, question) do
    # A bounded lexical union across every authorized project, then rank by
    # query terms and observed chronology. Include recent observations as
    # well as older matches. No arbitrary locator can reach the host.
    terms = Enum.take(WorkMemory.terms(question), 4)

    result =
      Enum.reduce_while(projects, {:ok, [], []}, fn project, {:ok, works, interpretations} ->
        pages =
          for kind <- ["work", "interpretation"],
              term <- ["" | terms],
              do: {kind, memory_page(state, project, kind, term, nil, 8)}

        hydrate_packet(pages, state, project, works, interpretations)
      end)

    with {:ok, works, interpretations} <- result do
      {:ok,
       WorkMemory.select(
         WorkMemory.time_filter(works, question, state.wall.()),
         interpretations,
         state.ledger["memory_corrections"],
         question
       )}
    end
  end

  defp cancel_work_queries(state) do
    fence = memory_fence(state)

    invalid =
      Enum.filter(state.active, fn {_, entry} ->
        entry.kind == :work_query and
          (running(state) != :ok or entry.scope != fence or
             not Map.has_key?(state.work_answers, entry.id))
      end)

    Enum.each(invalid, fn {_, entry} -> stop_worker(entry) end)

    answers =
      Map.filter(state.work_answers, fn {_, row} ->
        running(state) == :ok and row.scope == fence
      end)

    %{
      state
      | active: Map.drop(state.active, Enum.map(invalid, &elem(&1, 0))),
        work_answers: answers,
        work_answer_order: Enum.filter(state.work_answer_order, &Map.has_key?(answers, &1))
    }
  end

  defp running(%{storage_ok?: false}), do: {:error, :store_unavailable}
  defp running(%{world: %{mode: :paused}}), do: {:error, :paused}
  defp running(_), do: :ok

  defp authorize_project(state, id) do
    with :ok <- running(state), do: Policy.dispatch(state.world.mode, id, state.world.projects)
  end

  defp normalize_step(state, capability, version, args, project) do
    with :ok <- Capability.validate(capability, version, args, project),
         :ok <- availability(state, capability, args) do
      if capability == "workflow.draft" do
        normalize_recipe(args, project, capability, version)
      else
        {:ok, %{"capability" => capability, "version" => version, "args" => args}}
      end
    end
  end

  defp availability(state, id, args) do
    if MapSet.member?(state.enabled, id),
      do: availability_enabled(state, id, args),
      else: {:error, :capability_disabled}
  end

  defp availability_enabled(%{executor: nil}, "project.scan", _), do: {:error, :scan_unavailable}

  defp availability_enabled(state, "resource.read", args) do
    case state.executor do
      {module, _} ->
        if function_exported?(module, :read_resource, 5),
          do: Resources.check_read(state.ledger, args),
          else: {:error, :resource_read_unavailable}

      nil ->
        {:error, :resource_read_unavailable}
    end
  end

  defp availability_enabled(state, "reminder.create", args),
    do: if(args["due_at_ms"] > state.wall.(), do: :ok, else: {:error, :due_time_elapsed})

  defp availability_enabled(_, _, _), do: :ok

  defp cognitive_catalog(state) do
    state.enabled
    |> MapSet.to_list()
    |> Enum.filter(
      &(&1 in ["project.scan", "checkpoint.save", "reminder.create", "project.verify"])
    )
    |> Enum.reject(&(&1 == "project.scan" and is_nil(state.executor)))
    |> Enum.sort()
  end

  defp validate_steps(state, steps, project) do
    Enum.reduce_while(steps, :ok, fn step, :ok ->
      with :ok <- Capability.validate(step["capability"], step["version"], step["args"], project),
           :ok <- availability(state, step["capability"], step["args"]) do
        {:cont, :ok}
      else
        error -> {:halt, error}
      end
    end)
  end

  defp prepare_read(state, :auto, plan, body) do
    with {:ok, ledger, id} <- Ledger.issue_read(state.ledger),
         {:ok, preview, next} <- prepare(state, id, Map.put(plan, :managed_read, true), body) do
      case commit(next, ledger) do
        {:ok, next} -> {:ok, preview, next}
        {:error, next} -> {:error, :store_write_failed, next}
      end
    end
  end

  defp prepare_read(state, id, plan, body), do: prepare(state, id, plan, body)

  defp prepare(state, id, plan, body) do
    intent = Contract.digest(body)
    previews = Map.reject(state.previews, fn {_, p} -> p.expires <= state.clock.() end)

    cond do
      not (external_id?(id) or (Map.get(plan, :managed_read, false) and Ledger.managed_id?(id))) ->
        {:error, :invalid_operation_id}

      existing = Ledger.job(state.ledger, id) ->
        if existing["intent"] == intent,
          do: {:ok, %{already_submitted: true, job: existing}, state},
          else: {:error, :operation_conflict}

      map_size(previews) >= @max_previews and not Map.has_key?(previews, id) ->
        {:error, :preview_limit}

      true ->
        expires = state.clock.() + @approval_ms

        digest =
          Contract.digest({state.profile, state.session, @policy_version, id, expires, body})

        entry = %{
          plan: plan,
          digest: digest,
          intent: intent,
          expires: expires,
          session: state.session,
          body: body
        }

        preview = %{
          operation_id: id,
          digest: digest,
          expires_in_ms: @approval_ms,
          preview: body,
          policy_version: @policy_version
        }

        {:ok, preview, %{state | previews: Map.put(previews, id, entry)}}
    end
  end

  defp confirm(state, id, digest) do
    case state.previews[id] do
      nil ->
        case Ledger.job(state.ledger, id) do
          %{"digest" => ^digest} = job -> {:ok, %{already_submitted: true, job: job}, state}
          _ -> {:error, :unknown_preview}
        end

      entry ->
        with :ok <- authorize_project(state, entry.plan.project),
             true <-
               (entry.digest == digest and entry.session == state.session and
                  state.clock.() < entry.expires) || {:error, :invalid_or_expired_approval},
             true <-
               map_size(state.runs) +
                 Enum.count(state.active, fn {_, a} ->
                   a.kind in [:cognition, :world_interpretation]
                 end) < @max_runs ||
                 {:error, :busy},
             :ok <- revalidate(state, entry.plan),
             {:ok, ledger} <-
               Ledger.reserve(
                 state.ledger,
                 id,
                 digest,
                 job_type(entry.plan),
                 entry.plan.project,
                 state.wall.()
               ) do
          ledger = put_in(ledger, ["jobs", id, "intent"], entry.intent)
          ledger = update_in(ledger, ["jobs", id], &Map.merge(&1, job_metadata(entry.plan)))
          next = %{state | previews: Map.delete(state.previews, id)}

          commit_confirmation(next, ledger, id, entry)
        else
          {:duplicate, job} -> {:ok, %{already_submitted: true, job: job}, state}
          error -> error
        end
    end
  end

  defp revalidate(state, %{kind: :cognition} = plan) do
    with {:ok, route} <- select_route(state, plan.route_id),
         {:ok, _, digest} <-
           Cognition.prepare(
             plan.request,
             route,
             cognition_projection(state, plan.request),
             cognitive_catalog(state)
           ),
         true <- digest == plan.context_digest || {:error, :context_changed} do
      :ok
    end
  end

  defp revalidate(state, plan) do
    with :ok <- review_revision_current(state, plan),
         :ok <- revision_current(state, plan.recipe_ref),
         :ok <- revision_current(state, plan.edit),
         :ok <- world_question_current(state, plan),
         :ok <- Acquisition.check(state.ledger, plan.project, Map.get(plan, :question_ref)),
         :ok <- TaskSteps.check(state.ledger, plan.project, Map.get(plan, :task_step_ref)),
         :ok <- resource_read_available(state, plan),
         do: validate_steps(state, plan.steps, plan.project)
  end

  defp resource_read_available(state, %{
         steps: [%{"capability" => "resource.read", "args" => args}]
       }) do
    if resource_read_running?(state, args),
      do: {:error, :resource_read_in_progress},
      else: :ok
  end

  defp resource_read_available(_, _), do: :ok

  defp world_question_current(state, %{world_question: question, project: project}) do
    if question == WorldModel.Assistance.scan_question_id(project) and
         Enum.any?(
           world_model(state, project)["suggestions"],
           &(&1["capability"] == "project.scan")
         ),
       do: :ok,
       else: {:error, :question_resolved}
  end

  defp world_question_current(_, _), do: :ok

  defp review_revision_current(state, %{review_ref: revision, project: project}) do
    case review_card(state, project) do
      %{"revision" => ^revision, "scope" => %{"source_id" => source}} ->
        if review_source_live?(state, source, project), do: :ok, else: {:error, :source_not_live}

      _ ->
        {:error, :review_changed}
    end
  end

  defp review_revision_current(_, _), do: :ok

  defp revision_current(_, nil), do: :ok

  defp revision_current(state, {id, revision}) do
    if match?(%{"revision" => ^revision}, state.ledger["workflows"][id]),
      do: :ok,
      else: {:error, :workflow_revision_changed}
  end

  defp job_metadata(%{steps: [%{"capability" => "resource.read", "args" => args}]} = plan) do
    metadata = %{
      "world_question" =>
        Resources.question_id(args["project_id"], args["resource_id"], args["revision"]),
      "resource_ref" => Map.take(args, ~w(resource_id revision))
    }

    metadata =
      if Map.get(plan, :managed_read), do: Map.put(metadata, "managed_read", true), else: metadata

    case Map.get(plan, :question_ref) do
      nil -> metadata
      ref -> Map.put(metadata, "question_ref", ref)
    end
  end

  defp job_metadata(%{world_question: id} = plan) do
    metadata = %{"world_question" => id}
    if Map.get(plan, :managed_read), do: Map.put(metadata, "managed_read", true), else: metadata
  end

  defp job_metadata(%{kind: :cognition} = plan),
    do: %{"route" => plan.preview.route, "context_digest" => plan.context_digest}

  defp job_metadata(%{review_ref: revision, steps: [step]}),
    do: %{
      "review_revision" => revision,
      "review_text_digest" => Contract.digest(step["args"]["text"])
    }

  defp job_metadata(%{recipe_ref: {id, revision}}),
    do: %{"workflow_id" => id, "workflow_revision" => revision}

  defp job_metadata(%{edit: {id, revision}}),
    do: %{"workflow_id" => id, "workflow_revision" => revision}

  defp job_metadata(_), do: %{}

  defp job_type(%{kind: :cognition}), do: "cognition"
  defp job_type(%{kind: :workflow}), do: "workflow.run"
  defp job_type(%{steps: [step]}), do: step["capability"]

  defp select_route(state, nil) do
    route =
      state.routes
      |> Map.values()
      |> Enum.filter(&(&1.mode in [:local, :test]))
      |> Enum.sort_by(& &1.id)
      |> List.first()

    if route, do: {:ok, route}, else: {:error, :local_inference_unavailable}
  end

  defp select_route(state, id) do
    case state.routes[id] do
      nil -> {:error, :route_unavailable}
      route -> {:ok, route}
    end
  end

  # Durable dispatch ----------------------------------------------------------
  defp dispatch(state, id, %{kind: :cognition} = plan) do
    route = Map.fetch!(state.routes, plan.route_id)
    work = fn -> Cognition.complete(route, plan.preview, plan.project) end
    entry = %{kind: :cognition, id: id, project: plan.project, plan: plan}
    start_worker(state, entry, plan.request.timeout_ms, work)
  end

  defp dispatch(state, id, plan) do
    run = Map.merge(plan, %{index: 0, simulated?: false, session: state.session})
    send(self(), {:advance, id})
    %{state | runs: Map.put(state.runs, id, run)}
  end

  defp advance(state, id) do
    case state.runs[id] do
      nil ->
        state

      run ->
        advance_run(state, id, run)
    end
  end

  defp execute_step(state, id, run, step) do
    capability = step["capability"]

    step_id =
      if run.kind == :single and capability != "project.verify",
        do: id,
        else:
          if(capability == "project.verify", do: "sim-", else: "step-") <>
            binary_part(Contract.digest({id, run.index}), 0, 40)

    now = state.wall.()

    with :ok <- Capability.validate(capability, step["version"], step["args"], run.project),
         :ok <- availability(state, capability, step["args"]),
         {:ok, ledger} <- reserve_step(state.ledger, id, step_id, step, run, now) do
      execute_reserved(state, ledger, run, id, step_id, step, now)
    else
      _ -> finish_run(state, id, "failed")
    end
  end

  defp reserve_step(ledger, id, step_id, _, _, _) when id == step_id, do: {:ok, ledger}

  defp reserve_step(ledger, parent, step_id, step, run, now) do
    case Ledger.reserve(
           ledger,
           step_id,
           Contract.digest(step),
           step["capability"],
           run.project,
           now
         ) do
      {:ok, next} -> {:ok, put_in(next, ["jobs", step_id, "parent_id"], parent)}
      _ -> {:error, :step_conflict}
    end
  end

  defp save_recipe(ledger, %{edit: nil} = run, recipe, id, now) do
    Ledger.add(ledger, "workflows", id, %{
      "id" => id,
      "project_id" => run.project,
      "revision" => 1,
      "recipe" => recipe,
      "created_at_ms" => now,
      "revisions" => [recipe]
    })
  end

  defp save_recipe(ledger, %{edit: {id, expected}}, recipe, _, now) do
    case ledger["workflows"][id] do
      %{"revision" => ^expected, "revisions" => revisions} = record when length(revisions) < 32 ->
        updated =
          Map.merge(record, %{
            "revision" => expected + 1,
            "recipe" => recipe,
            "updated_at_ms" => now,
            "revisions" => revisions ++ [recipe]
          })

        {:ok, put_in(ledger, ["workflows", id], updated)}

      _ ->
        {:error, :workflow_revision_changed_or_limit}
    end
  end

  defp step_success(state, ledger, id, step_id, run, status) do
    now = state.wall.()
    ledger = Ledger.settle(ledger, step_id, status, now)
    next_run = %{run | index: run.index + 1, simulated?: run.simulated? or status == "simulated"}
    done? = next_run.index >= length(run.steps)
    ledger = put_in(ledger, ["jobs", id, "step"], next_run.index)

    ledger =
      if done?,
        do:
          Ledger.settle(
            ledger,
            id,
            if(next_run.simulated?, do: "simulated", else: "verified"),
            now
          ),
        else: ledger

    case commit(state, ledger) do
      {:ok, next} ->
        if done? do
          schedule(%{next | runs: Map.delete(next.runs, id)})
        else
          send(self(), {:advance, id})
          %{next | runs: Map.put(next.runs, id, next_run)}
        end

      {:error, next} ->
        next
    end
  end

  defp step_failure(state, ledger, id, step_id, status) do
    ledger =
      ledger
      |> Ledger.settle(step_id, status, state.wall.())
      |> Ledger.settle(id, status, state.wall.())

    case commit(%{state | runs: Map.delete(state.runs, id)}, ledger) do
      {_, next} -> next
    end
  end

  defp finish_run(state, id, status) do
    ledger = Ledger.settle(state.ledger, id, status, state.wall.())

    case commit(%{state | runs: Map.delete(state.runs, id)}, ledger) do
      {_, next} -> next
    end
  end

  # External work: one bounded supervised task per active job ----------------
  defp start_worker(state, entry, timeout, fun) do
    trace = Trace.trace_id()
    fields = worker_trace(entry) |> Map.put(:trace, trace)
    started = System.monotonic_time(:millisecond)

    if entry.kind == :world_interpretation do
      Trace.emit(
        :interpretation_started,
        Map.merge(fields, %{
          timeout_ms: timeout,
          attempts: get_in(state.ledger, ["world_knowledge", entry.id, "attempts"]),
          retry_reason: entry.previous_reason,
          queue_depth: length(state.attention),
          active_count: map_size(state.active) + 1
        })
      )
    else
      Trace.emit(
        :worker_started,
        Map.merge(fields, %{timeout_ms: timeout, active_count: map_size(state.active) + 1})
      )
    end

    task =
      Task.Supervisor.async_nolink(state.workers, fn ->
        Process.flag(:sensitive, true)

        Trace.with_context(fields, fn ->
          try do
            fun.()
          rescue
            error ->
              Trace.exception(:worker_exception, error, __STACKTRACE__, %{
                component: :runtime,
                stage: :task
              })

              {:error, :worker_failed}
          catch
            kind, _ ->
              Trace.emit(:worker_exception, %{component: :runtime, stage: :task, reason: kind})
              {:error, :worker_failed}
          end
        end)
      end)

    timer = Process.send_after(self(), {:deadline, task.ref}, timeout)

    entry =
      Map.merge(entry, %{
        task: task,
        timer: timer,
        deadline: state.clock.() + timeout,
        trace: trace,
        trace_started: started
      })

    %{state | active: Map.put(state.active, task.ref, entry)}
  rescue
    error ->
      Trace.exception(
        :worker_exception,
        error,
        __STACKTRACE__,
        Map.put(worker_trace(entry), :stage, :launch)
      )

      settle_worker(state, entry, {:error, :worker_unavailable})
  end

  defp worker_trace(entry) do
    context = if entry.kind == :world_interpretation, do: entry.context, else: %{}
    binding = Map.get(entry, :binding)
    anchor = Enum.find(context["evidence"] || [], &(&1["id"] == context["anchor_id"])) || %{}
    data = anchor["data"] || %{}

    %{
      component: :runtime,
      commit: data["commit"],
      resource: data["resource_id"],
      offset: get_in(data, ["coverage", "offset"]),
      project: Map.get(entry, :project),
      kind: Map.get(entry, :kind),
      context: context["id"],
      anchor: context["anchor_id"],
      purpose: context["purpose"],
      route: Map.get(entry, :route_id),
      trace: Map.get(entry, :trace),
      worker_id: Map.get(entry, :id),
      generation: if(is_tuple(binding) and tuple_size(binding) == 3, do: elem(binding, 1)),
      evidence_count:
        if(entry.kind == :work_query,
          do: length(entry.packet),
          else: length(context["evidence"] || [])
        )
    }
  end

  defp settle_worker(state, %{kind: :scan, id: id, step_id: step_id, project: project}, result) do
    case state.runs[id] do
      nil ->
        state

      run ->
        with :ok <- authorize_project(state, project),
             {:ok, facts} <- result,
             {:ok, ledger} <- Ledger.scan(state.ledger, project, facts, state.wall.()) do
          ledger = put_in(ledger, ["projects", project, "scan_stale"], false)
          step_success(state, ledger, id, step_id, run, "verified")
        else
          _ ->
            status =
              worker_failure_status(result)

            step_failure(
              state,
              Ledger.mark_scan_stale(state.ledger, project),
              id,
              step_id,
              status
            )
        end
    end
  end

  defp settle_worker(state, %{kind: :resource_read} = entry, result) do
    case state.runs[entry.id] do
      nil ->
        state

      run ->
        with :ok <- authorize_project(state, entry.project),
             :ok <- Acquisition.check(state.ledger, entry.project, Map.get(run, :question_ref)),
             :ok <- TaskSteps.check(state.ledger, entry.project, Map.get(run, :task_step_ref)),
             {:ok, value} <- result,
             {:ok, ledger} <-
               Resources.record(
                 state.ledger,
                 entry.args,
                 value,
                 entry.step_id,
                 entry.task_context,
                 state.wall.()
               ) do
          step_success(state, ledger, entry.id, entry.step_id, run, "verified")
        else
          _ ->
            status =
              worker_failure_status(result)

            step_failure(state, state.ledger, entry.id, entry.step_id, status)
        end
    end
  end

  defp settle_worker(state, %{review?: true, phase: :scan} = entry, result) do
    if review_current?(state, entry) do
      {ledger, fresh?} =
        settle_scan(result, state, entry)

      # Preserve the admission-time checkpoint reference; only the read-only scan
      # phase may replace the earlier Git snapshot before the model is dispatched.
      prior = ledger["jobs"][entry.id]["evidence"]

      evidence =
        if fresh? do
          git =
            Review.evidence(entry.scope, Ledger.projection(ledger, entry.project), true)
            |> Enum.filter(&(&1["id"] == "git"))

          Enum.reject(prior, &(&1["id"] == "git")) ++ git
        else
          prior
        end

      ledger = put_in(ledger, ["jobs", entry.id, "evidence"], evidence)

      case commit(state, ledger) do
        {:ok, next} -> start_review_model(next, entry)
        {:error, next} -> next
      end
    else
      finish_review(state, entry, "stale", :scope_changed)
    end
  end

  defp settle_worker(state, %{review?: true, phase: :model} = entry, result) do
    cond do
      not review_current?(state, entry) ->
        finish_review(state, entry, "stale", :scope_changed)

      match?({:ok, _}, result) ->
        {:ok, value} = result
        finish_review(state, entry, "completed", value)

      match?({:error, :structured_output_unavailable}, result) ->
        finish_review(state, entry, "unavailable", :structured_output_unavailable)

      match?({:error, _}, result) ->
        {:error, reason} = result
        finish_review(state, entry, "failed", reason)

      true ->
        finish_review(state, entry, "failed", :invalid_review_result)
    end
  end

  defp settle_worker(state, %{kind: :work_query} = entry, result) do
    if running(state) == :ok and entry.scope == memory_fence(state) and
         Map.has_key?(state.work_answers, entry.id) do
      answer =
        case result do
          {:ok, answer} -> answer
          {:error, reason} when is_atom(reason) -> WorkMemory.fallback(entry.packet, reason)
          _ -> WorkMemory.fallback(entry.packet, :invalid_work_answer)
        end

      put_in(state, [:work_answers, entry.id, :answer], answer)
    else
      state
    end
  end

  defp settle_worker(state, %{kind: :world_interpretation} = entry, result) do
    {status, value} =
      cond do
        not attention_current?(state, entry) ->
          {"cancelled", :context_invalidated}

        match?({:ok, _}, result) ->
          {:ok, candidate} = result

          validate_interpretation(entry, candidate)

        match?({:error, _}, result) ->
          {:error, reason} = result
          {"failed", if(is_atom(reason), do: reason, else: :inference_failed)}

        true ->
          {"failed", :invalid_interpretation}
      end

    ledger = Knowledge.settle(state.ledger, entry.id, status, value, state.wall.())
    {persisted, next} = commit(state, ledger)

    Trace.emit(
      :interpretation_finished,
      Map.merge(worker_trace(entry), %{
        status: status,
        reason: if(status != "accepted", do: value),
        retained: persisted == :ok,
        revision: next.ledger["revision"],
        duration_ms:
          if(entry[:trace_started], do: System.monotonic_time(:millisecond) - entry.trace_started),
        attempts: get_in(next.ledger, ["world_knowledge", entry.id, "attempts"])
      })
    )

    next
  end

  defp settle_worker(state, %{kind: :cognition, id: id, plan: plan}, result) do
    {status, value} =
      case result do
        {:ok, value} ->
          if authorize_project(state, plan.project) == :ok and revalidate(state, plan) == :ok,
            do: {"completed", value},
            else: {"stale", %{error: :context_changed}}

        {:error, reason} when reason in [:deadline_elapsed, :worker_failed] ->
          {"uncertain", %{error: reason, provider_stop: :unknown}}

        {:error, reason} ->
          {"failed", %{error: reason}}

        _ ->
          {"failed", %{error: :invalid_completion}}
      end

    ledger = Ledger.settle(state.ledger, id, status, state.wall.())

    case commit(state, ledger) do
      {:ok, next} -> remember_result(next, id, value)
      {:error, next} -> next
    end
  end

  defp fail_worker(state, ref, reason) do
    case Map.pop(state.active, ref) do
      {nil, _} ->
        state

      {entry, active} ->
        Trace.emit(
          :worker_failed,
          Map.merge(worker_trace(entry), %{reason: reason, status: :failed})
        )

        stop_worker(entry)
        settle_worker(%{state | active: active}, entry, {:error, reason})
    end
  end

  defp stop_worker(entry) do
    Process.cancel_timer(entry.timer)
    Process.demonitor(entry.task.ref, [:flush])
    Process.exit(entry.task.pid, :kill)
  end

  defp cancel_job(state, id) do
    entries =
      Enum.filter(state.active, fn {_, entry} ->
        entry.id == id and entry.kind != :world_interpretation
      end)

    cond do
      state.review_pending && state.review_pending.id == id ->
        commit(
          %{state | review_pending: nil},
          Ledger.settle(state.ledger, id, "cancelled", state.wall.())
        )

      entries != [] ->
        ledger =
          settle_cancelled_jobs(entries, state)

        # A cancelled review never publishes late output, although provider stop is unknown.
        status =
          cancel_entries(entries)

        ledger = Ledger.settle(ledger, id, status, state.wall.())

        next = %{
          state
          | active: Map.drop(state.active, Enum.map(entries, &elem(&1, 0))),
            runs: Map.delete(state.runs, id),
            previews: Map.delete(state.previews, id)
        }

        commit(next, ledger)

      Map.has_key?(state.runs, id) ->
        commit(
          %{state | runs: Map.delete(state.runs, id)},
          Ledger.settle(state.ledger, id, "cancelled", state.wall.())
        )

      Map.has_key?(state.previews, id) ->
        {:ok, %{state | previews: Map.delete(state.previews, id)}}

      true ->
        :unknown
    end
  end

  defp remember_result(state, id, result) do
    order = Enum.take([id | Enum.reject(state.result_order, &(&1 == id))], @max_results)
    %{state | result_order: order, results: Map.take(Map.put(state.results, id, result), order)}
  end

  # One durable admission per scope; one supervised review and one coalescing slot.
  # The trusted host drives admission from its existing activity poll, not a new timer.
  defp admit_review(%{background_route: route}, _, _, :automatic, _) when not is_nil(route),
    do: {:error, :background_world_enabled}

  defp admit_review(state, project, route_id, kind, note) when kind in [:automatic, :manual] do
    with :ok <- authorize_project(state, project),
         true <- (is_nil(route_id) or Contract.id?(route_id)) || {:error, :invalid_route},
         true <- (is_nil(note) or Contract.text?(note, 1024)) || {:error, :invalid_note},
         row when not is_nil(row) <- review_row(state, project, kind),
         true <-
           review_source_live?(state, row["source_id"], project) || {:error, :source_not_live} do
      scope = Review.scope(row, Atom.to_string(kind))
      id = Review.key(scope)

      case Ledger.job(state.ledger, id) do
        %{} = existing ->
          {:ok, existing, state}

        nil ->
          build_review(scope, state, project, route_id, id, note)
      end
    else
      nil -> {:error, :no_eligible_session}
      {:error, _} = error -> error
    end
  end

  defp admit_review(_, _, _, _, _), do: {:error, :invalid_review_request}

  defp review_row(state, project, :manual),
    do: Review.latest(state.ledger["review_sessions"], project)

  defp review_row(state, project, :automatic) do
    state.review_candidates
    |> Map.values()
    |> Enum.map(&state.ledger["review_sessions"][&1])
    |> Enum.filter(&(&1 && &1["project_id"] == project && Review.eligible?(&1)))
    |> Enum.max_by(&{&1["ended_at_ms"], &1["id"]}, fn -> nil end)
  end

  defp review_source_live?(state, source, project) do
    case state.world.streams[source] do
      %{generation: gen, session: session, project_id: pin} ->
        not is_nil(gen) and
          ((session == :active and pin == project) or (session == :idle and pin in [nil, project]))

      _ ->
        false
    end
  end

  defp review_current?(state, entry) do
    running(state) == :ok and entry.epoch == state.session and
      MapSet.member?(state.world.projects, entry.project) and
      review_source_live?(state, entry.scope["source_id"], entry.project) and
      Map.has_key?(state.ledger["review_sessions"], entry.scope["session_id"]) and
      get_in(state.ledger, ["jobs", entry.id, "status"]) in ["pending", "running"]
  end

  defp review_busy?(state),
    do: Enum.any?(state.active, fn {_, e} -> Map.get(e, :review?, false) end)

  defp enqueue_review(state, entry) do
    if review_busy?(state) do
      state =
        replace_pending_review(state)

      if state.storage_ok?, do: %{state | review_pending: entry}, else: state
    else
      start_review(state, entry)
    end
  end

  defp start_pending_review(%{review_pending: nil} = state), do: state

  defp start_pending_review(state) do
    if review_busy?(state),
      do: state,
      else: start_review(%{state | review_pending: nil}, state.review_pending)
  end

  defp start_review(state, entry) do
    if review_current?(state, entry) do
      entry = Map.put(entry, :cutoff, state.clock.() + 30_000)
      ledger = put_in(state.ledger, ["jobs", entry.id, "status"], "running")

      case commit(state, ledger) do
        {:ok, next} ->
          maybe_scan_review(next, entry)

        {:error, next} ->
          next
      end
    else
      finish_review(state, entry, "stale", :scope_changed)
    end
  end

  defp volatile_evidence(state, entry) do
    evidence = state.ledger["jobs"][entry.id]["evidence"]

    evidence =
      Enum.map(evidence, fn fact ->
        case state.ledger["checkpoints"][fact["record_id"]] do
          %{"text" => text} -> Map.put(fact, "text", text)
          _ -> fact
        end
      end)

    if entry.note,
      do:
        evidence ++
          [
            Review.fact(
              "note",
              "user_note",
              "operator",
              entry.scope["ended_at_ms"],
              "user_supplied",
              entry.note
            )
          ],
      else: evidence
  end

  defp start_review_model(state, entry) do
    route = state.routes[entry.route_id]
    remaining = entry.cutoff - state.clock.()
    evidence = volatile_evidence(state, entry)
    entry = Map.merge(entry, %{phase: :model, model_evidence: evidence})

    cond do
      not review_current?(state, entry) ->
        finish_review(state, entry, "stale", :scope_changed)

      is_nil(route) or not route.structured? ->
        finish_review(state, entry, "unavailable", :qualified_model_required)

      remaining <= 0 ->
        finish_review(state, entry, "failed", :deadline_elapsed)

      true ->
        start_worker(state, entry, remaining, fn ->
          Cognition.review(route, entry.scope, evidence)
        end)
    end
  end

  defp finish_review(state, entry, status, value) do
    ledger = Ledger.settle(state.ledger, entry.id, status, state.wall.())

    ledger =
      if is_atom(value),
        do: put_in(ledger, ["jobs", entry.id, "reason"], Atom.to_string(value)),
        else: ledger

    case commit(state, ledger) do
      {:ok, next} ->
        next =
          if status in ["completed", "failed", "unavailable"] and
               Map.has_key?(entry, :model_evidence),
             do:
               remember_result(next, entry.id, %{
                 "review" => if(status == "completed", do: value, else: nil),
                 "evidence" => entry.model_evidence
               }),
             else: next

        start_pending_review(next)

      {:error, next} ->
        next
    end
  end

  defp invalidate_reviews(state, sources) do
    active_ids =
      for {_, e} <- state.active,
          Map.get(e, :review?, false) and
            e.scope["source_id"] in sources,
          do: e.id

    pending = state.review_pending

    ids =
      if pending && pending.scope["source_id"] in sources,
        do: [pending.id | active_ids],
        else: active_ids

    state =
      Enum.reduce(ids, state, fn id, acc ->
        case cancel_job(acc, id) do
          {_, next} -> next
          :unknown -> acc
        end
      end)

    private_ids =
      for {id, job} <- state.ledger["jobs"],
          get_in(job, ["scope", "source_id"]) in sources,
          do: id

    %{
      state
      | review_candidates: Map.drop(state.review_candidates, sources),
        results: Map.drop(state.results, private_ids),
        result_order: state.result_order -- private_ids,
        previews: Map.reject(state.previews, fn {_, p} -> Map.has_key?(p.plan, :review_ref) end)
    }
  end

  defp forget_review_records(ledger, project) do
    ledger
    |> update_in(
      ["review_sessions"],
      &Map.reject(&1, fn {_, row} -> row["project_id"] == project end)
    )
    |> update_in(["jobs"], fn jobs ->
      forget_review_jobs(jobs, project)
    end)
  end

  defp review_card(state, project) do
    rows = state.ledger["review_sessions"]
    closed = Review.latest_closed(rows, project)

    job =
      state.ledger["jobs"]
      |> Map.values()
      |> Enum.filter(fn job ->
        job["type"] == "session.review" and job["project_id"] == project and
          Map.has_key?(rows, get_in(job, ["scope", "session_id"]))
      end)
      |> Enum.max_by(&{get_in(&1, ["scope", "ended_at_ms"]), &1["created_at_ms"], &1["id"]}, fn ->
        nil
      end)

    job =
      if job && (is_nil(closed) or job["scope"]["ended_at_ms"] >= closed["ended_at_ms"]),
        do: job,
        else: nil

    scope =
      if job,
        do: job["scope"],
        else: if(closed, do: Review.scope(closed, "deterministic"), else: nil)

    projection = recall(state, project)

    card =
      build_review_card(scope, job, state, projection)

    Map.put(card, "revision", Contract.digest(card))
  end

  # Persistence, temporal projections and scheduling -------------------------
  defp world_model(state, project, limit \\ 16) do
    WorldModel.project(
      state.ledger,
      state.world,
      project,
      state.wall.(),
      state.anchor_mono,
      state.anchor_wall,
      limit
    )
  end

  defp cognition_projection(state, %Request{kind: :brief_world, project_id: project}) do
    state |> world_model(project) |> WorldModel.Context.compile()
  end

  defp cognition_projection(state, request), do: recall(state, request.project_id)

  defp recall(state, id) do
    sources = World.snapshot(state.world).sources

    focus =
      sources
      |> Enum.filter(fn {_, s} -> s.project_id == id end)
      |> Enum.map(fn {source, s} ->
        %{
          "source_id" => source,
          "observing_focus" => s.observing_focus?,
          "session" => Atom.to_string(s.session)
        }
      end)
      |> Enum.sort_by(& &1["source_id"])

    focus_state =
      cond do
        Enum.any?(focus, & &1["observing_focus"]) ->
          "observed"

        map_size(sources) == 0 or
            Enum.any?(sources, fn {_, s} -> not s.connected? or s.session == :unknown end) ->
          "unknown"

        true ->
          "not_observed"
      end

    projection = Ledger.projection(state.ledger, id)
    scan = get_in(projection, ["facts", "scan"])

    projection =
      if scan && state.wall.() - scan["scanned_at_ms"] > 300_000,
        do: put_in(projection, ["facts", "scan_stale"], true),
        else: projection

    intent = Intent.view(state.ledger, id)

    projection
    |> Map.put("focus", %{"state" => focus_state, "sources" => focus})
    |> Map.put("continuation", %{
      "selected" => intent["selected"],
      "tasks" => Enum.take(intent["tasks"], 8),
      "task_plans" => Planning.view(state.ledger, id, 8),
      "acquisition_plans" => Acquisition.rows(state.ledger, id, 8),
      "resources" => Enum.take(Resources.view(state.ledger, id), 8),
      "consolidation" => History.summarize(continuation_evidence(state.ledger, id)),
      "open_questions" =>
        (intent["questions"] ++
           Knowledge.questions(state.ledger, id, 8) ++
           Resources.questions(state.ledger, Enum.take(Resources.rows(state.ledger, id), 8)))
        |> Enum.filter(&(&1["status"] == "open"))
        |> Enum.take(8)
    })
  end

  defp continuation_evidence(ledger, project) do
    {resources, _} = ResourceHistory.rows(ledger, project, 8)

    episodes =
      ledger["episodes"]
      |> Enum.filter(&(&1["project_id"] == project))
      |> Enum.take(8)
      |> Enum.map(&Knowledge.episode_evidence/1)

    resources ++ episodes
  end

  defp admit_project_status(ledger, project, facts, now) do
    scan = get_in(ledger, ["projects", project, "scan"])

    if is_nil(scan) or Map.delete(scan, "scanned_at_ms") != facts or
         get_in(ledger, ["projects", project, "scan_stale"]) or
         now - scan["scanned_at_ms"] >= 60_000 do
      {:ok, updated} = Ledger.scan(ledger, project, facts, now)
      updated
    else
      ledger
    end
  end

  defp ingest_transition(state, batch, now) do
    result =
      Enum.reduce_while(batch, {:ok, state.world, state.ledger, []}, fn obs,
                                                                        {:ok, world, ledger,
                                                                         promoted} ->
        with {:ok, next} <- ingest_observation(ledger, world, obs, now),
             {:ok, restored, moved} <- restore_checkout_group(state, ledger, obs, promoted),
             {:ok, updated} <- admit_observation(state, restored, obs) do
          {:cont, {:ok, next, updated, promoted ++ moved}}
        else
          error -> {:halt, error}
        end
      end)

    reply =
      case result do
        {:ok, world, ledger, promoted} ->
          case update_world(state, world, ledger, promoted) do
            {:ok, next} -> {:reply, :ok, schedule(next)}
            {:error, next} -> {:reply, {:error, :store_write_failed}, next}
          end

        error ->
          {:reply, error, state}
      end

    {:reply, outcome, next} = reply

    Enum.each(batch, fn
      %Jarvis.Observation{source_id: source, kind: kind, data: data} = obs
      when source == state.world.checkout_source and kind != :heartbeat ->
        apply_sample(data, outcome, kind, obs, next)

      _ ->
        :ok
    end)

    reply
  end

  defp recovery_bases(state, project) do
    hot = Knowledge.recovery_bases(state.ledger, project, state.world.checkout_source)

    cold =
      if state.store == Jarvis.Store.SQLite and
           WorldModel.Archive.counts(state.ledger, project)["work"] > 0 do
        case Jarvis.Store.SQLite.cold_bases(state.store_ref, state.ledger["revision"], project) do
          {:ok, rows} -> rows
          _ -> []
        end
      else
        []
      end

    Enum.uniq(hot ++ cold)
  end

  defp restore_checkout_group(
         state,
         ledger,
         %Jarvis.Observation{kind: kind, data: data},
         promoted
       )
       when kind in [:checkout_commit, :checkout_older, :checkout_reconcile] do
    project = data.project_id
    commit_id = if kind == :checkout_reconcile, do: data.base, else: data.sample["commit"]

    if state.store == Jarvis.Store.SQLite and
         WorldModel.Archive.counts(ledger, project)["work"] > 0 and
         not Enum.any?(promoted, fn {kind, row} ->
           kind == "work" and row["project_id"] == project and row["data"]["commit"] == commit_id
         end) do
      with {:ok, rows} <-
             Jarvis.Store.SQLite.cold_commit(
               state.store_ref,
               state.ledger["revision"],
               project,
               commit_id
             ),
           true <-
             length(ledger["work_samples"]) + Enum.count(rows, &(elem(&1, 0) == "work")) <=
               Knowledge.work_capacity() || {:error, :checkout_history_full},
           true <-
             map_size(ledger["world_knowledge"]) +
               Enum.count(rows, &(elem(&1, 0) == "interpretation")) <=
               Knowledge.interpretation_capacity() || {:error, :checkout_interpretation_full} do
        restored = WorldModel.Archive.restore(ledger, rows)
        # Promoted frozen supporting evidence may still be cold. Check exact
        # equality before adding a retention reference; old inline-only legacy
        # copies remain frozen without inventing independently retained rows.
        refs =
          restore_archive_refs(rows, restored, state, project)

        {:ok, Map.put(restored, "archive_refs", refs), rows}
      end
    else
      {:ok, ledger, []}
    end
  end

  defp restore_checkout_group(_, ledger, _, _), do: {:ok, ledger, []}

  defp admit_observation(state, ledger, %Jarvis.Observation{kind: :work_sample, data: data} = obs) do
    now = state.wall.()

    result =
      if obs.source_id == state.world.checkout_source do
        Knowledge.record_checkout_work(ledger, data.project_id, data.sample, obs.source_id, now)
      else
        Knowledge.record_legacy_work(
          ledger,
          data.project_id,
          data.sample,
          obs.source_id,
          state.world.checkout_source,
          now
        )
      end

    with {:ok, next} <- result do
      {:ok, admit_project_status(next, data.project_id, data.sample["scan"], now)}
    end
  end

  defp admit_observation(
         state,
         ledger,
         %Jarvis.Observation{kind: :checkout_commit, data: data} = obs
       ) do
    now = state.wall.()

    with {:ok, next} <-
           Knowledge.record_commit(
             ledger,
             data.project_id,
             data.sample,
             obs.source_id,
             data.previous,
             now
           ) do
      {:ok, admit_project_status(next, data.project_id, data.sample["scan"], now)}
    end
  end

  defp admit_observation(
         state,
         ledger,
         %Jarvis.Observation{kind: :checkout_backfill, data: data} = obs
       ) do
    with {:ok, next} <-
           Knowledge.record_backfill(
             ledger,
             data.project_id,
             data.sample,
             obs.source_id,
             data.previous,
             state.wall.()
           ),
         true <-
           (state.store != Jarvis.Store.SQLite or Jarvis.Store.SQLite.backfill_fits?(next)) ||
             {:error, :checkout_history_byte_budget} do
      {:ok, next}
    end
  end

  defp admit_observation(
         state,
         ledger,
         %Jarvis.Observation{kind: :checkout_verification, data: data} = obs
       ) do
    Knowledge.record_checkout_work(
      ledger,
      data.project_id,
      data.sample,
      obs.source_id,
      state.wall.()
    )
  end

  defp admit_observation(
         state,
         ledger,
         %Jarvis.Observation{kind: :checkout_investigation, data: data} = obs
       ) do
    Jarvis.Core.WorldModel.Investigation.admit(ledger, data, obs.source_id, state.wall.())
  end

  defp admit_observation(state, ledger, %Jarvis.Observation{kind: :checkout_manifest, data: data}) do
    {:ok, Jarvis.Core.WorldModel.CheckoutWorkspace.admit(ledger, data, state.wall.())}
  end

  defp admit_observation(
         state,
         ledger,
         %Jarvis.Observation{kind: :checkout_older, data: data} = obs
       ) do
    Jarvis.Core.WorldModel.OlderHistory.admit(
      ledger,
      data.project_id,
      data.previous,
      data.child,
      data.sample,
      obs.source_id,
      state.wall.()
    )
  end

  defp admit_observation(
         state,
         ledger,
         %Jarvis.Observation{kind: :checkout_reconcile, data: data} = obs
       ) do
    with {:ok, next} <-
           Knowledge.reconcile_checkout(
             ledger,
             data.project_id,
             data.previous,
             data.base,
             data.head,
             obs.source_id,
             state.wall.()
           ) do
      {:ok, Jarvis.Core.WorldModel.OlderHistory.reconcile(next, data.project_id)}
    end
  end

  defp admit_observation(state, ledger, %Jarvis.Observation{kind: :project_status, data: data}),
    do: {:ok, admit_project_status(ledger, data.project_id, data.facts, state.wall.())}

  defp admit_observation(_, ledger, _), do: {:ok, ledger}

  defp ingest_observation(
         ledger,
         world,
         %Jarvis.Observation{kind: :resource, data: data} = obs,
         now
       ) do
    with :ok <- Jarvis.Observation.validate(obs),
         true <-
           is_nil(data.resource_id) or
             ResourceHistory.current?(ledger, data.project_id, data.resource_id, data.revision) do
      World.ingest(world, obs, now)
    else
      false -> {:error, :unknown_or_stale_resource}
      error -> error
    end
  end

  defp ingest_observation(ledger, world, %Jarvis.Observation{kind: :checkout_commit} = obs, now) do
    with :ok <- Jarvis.Observation.validate(obs),
         true <-
           ledger["checkout_frontiers"][obs.data.project_id] == obs.data.previous ||
             {:error, :checkout_frontier_changed} do
      World.ingest(world, obs, now)
    end
  end

  defp ingest_observation(_, world, obs, now), do: World.ingest(world, obs, now)

  defp expire_sources(state, now) do
    world = World.expire(state.world, now, state.ttl)

    if world == state.world do
      state
    else
      case update_world(state, world) do
        {_, next} -> schedule(next)
      end
    end
  end

  defp world_transition(state, {:ok, world}), do: world_reply(state, world, :ok)
  defp world_transition(state, error), do: {:reply, error, state}

  defp world_reply(state, world, reply) do
    case update_world(state, world) do
      {:ok, next} -> {:reply, reply, schedule(next)}
      {:error, next} -> {:reply, {:error, :store_write_failed}, next}
    end
  end

  defp update_world(state, world), do: update_world(state, world, state.ledger)

  defp update_world(state, world, base_ledger), do: update_world(state, world, base_ledger, [])

  defp update_world(state, world, base_ledger, promoted) do
    new = Enum.take_while(world.episodes, &(&1 not in state.world.episodes))

    episodes =
      Enum.map(new, fn e ->
        %{
          "id" => Contract.digest({state.session, e}),
          "source_id" => e.source_id,
          "project_id" => e.project_id,
          "started_at_ms" => max(0, state.anchor_wall + e.started_at_ms - state.anchor_mono),
          "ended_at_ms" => max(0, state.anchor_wall + e.ended_at_ms - state.anchor_mono),
          "duration_ms" => Jarvis.Episode.duration_ms(e),
          "reason" => Atom.to_string(e.reason)
        }
        |> Intent.attach(state.ledger, e.project_id)
      end)

    ledger =
      update_in(base_ledger, ["episodes"], &Enum.take(episodes ++ &1, world.episode_limit))

    open = if world.episode_limit == 0, do: %{}, else: open_boundaries(state, world)
    ledger = Map.put(ledger, "open_focus", open)

    ledger =
      ResourceHistory.capture(ledger, state.world, world, state.anchor_mono, state.anchor_wall)

    {sessions, eligible, broken} =
      if world.episode_limit == 0 do
        {%{}, [], Map.keys(world.streams)}
      else
        Review.advance(
          ledger["review_sessions"],
          state.world,
          world,
          state.session,
          state.anchor_mono,
          state.anchor_wall
        )
      end

    ledger = Map.put(ledger, "review_sessions", sessions)

    candidates =
      Enum.reduce(eligible, Map.drop(state.review_candidates, broken), fn row, acc ->
        Map.put(acc, row["source_id"], row["id"])
      end)

    case commit(%{state | world: world, review_candidates: candidates}, ledger, promoted) do
      {:ok, next} ->
        next = if broken == [], do: next, else: invalidate_reviews(next, broken)
        if next.storage_ok?, do: {:ok, next}, else: {:error, next}

      error ->
        error
    end
  end

  # Persist only a coarse semantic focus boundary, never raw observation data.
  # A crash recovers it at the last committed boundary rather than the reboot time.
  defp open_boundaries(state, world) do
    world.streams
    |> Enum.reduce(%{}, fn {id, stream}, acc ->
      if is_integer(stream.started_at_ms) and is_integer(stream.last_seen_at_ms) and
           stream.project_id do
        marker_id = Contract.digest({state.session, id, stream.project_id, stream.started_at_ms})
        start = max(0, state.anchor_wall + stream.started_at_ms - state.anchor_mono)
        stop = max(start, state.anchor_wall + stream.last_seen_at_ms - state.anchor_mono)
        prior = state.ledger["open_focus"][id]

        marker =
          update_boundary(prior, marker_id, stop, id, stream, start, state)

        Map.put(acc, id, marker)
      else
        acc
      end
    end)
  end

  defp commit(state, ledger), do: commit(state, ledger, [])
  defp commit(%{storage_ok?: false} = state, _, _), do: {:error, state}
  defp commit(%{ledger: current} = state, ledger, []) when current == ledger, do: {:ok, state}

  defp commit(state, ledger, promoted) do
    ledger = ledger |> Resources.prune() |> ResourceHistory.prune()

    ledger =
      if Enum.any?(
           ~w(episodes scan_history work_samples projects resources resource_history),
           &(state.ledger[&1] != ledger[&1])
         ),
         do: Knowledge.prune(ledger),
         else: ledger

    ledger =
      update_ledger(state, ledger)

    ledger = Intent.prune(ledger)

    ledger =
      if Enum.any?(
           ~w(intent episodes resource_history resources task_plans),
           &(state.ledger[&1] != ledger[&1])
         ),
         do: Planning.prune(ledger, state.wall.()),
         else: ledger

    ledger =
      if Enum.any?(
           ~w(intent world_knowledge resources acquisition_plans),
           &(state.ledger[&1] != ledger[&1])
         ),
         do: Acquisition.prune(ledger),
         else: ledger

    ledger =
      if state.ledger["world_knowledge"] != ledger["world_knowledge"],
        do: HistorySchedule.prune(ledger),
        else: ledger

    {ledger, moved} =
      if state.store == Jarvis.Store.SQLite do
        pinned =
          (state.attention ++ Map.values(state.active))
          |> Enum.flat_map(fn entry -> get_in(entry, [:context, "evidence"]) || [] end)
          |> Enum.map(& &1["id"])

        pinned = pinned ++ Enum.map(promoted, fn {_, row} -> row["id"] end)
        Jarvis.Core.WorldModel.Archive.plan(ledger, pinned)
      else
        {ledger, []}
      end

    next = Ledger.bump(ledger)

    started = System.monotonic_time(:millisecond)

    result =
      if state.store == Jarvis.Store.SQLite do
        Jarvis.Store.SQLite.save(
          state.store_ref,
          state.ledger["revision"],
          state.ledger,
          next,
          {moved, promoted}
        )
      else
        state.store.save(state.store_ref, state.ledger["revision"], next)
      end

    Trace.emit(
      :store_save,
      Map.merge(Trace.outcome(result), %{
        component: :store,
        previous_revision: state.ledger["revision"],
        revision: next["revision"],
        duration_ms: System.monotonic_time(:millisecond) - started
      })
    )

    committed_store(result, state, next)
  rescue
    error ->
      Trace.exception(:store_failure, error, __STACKTRACE__, %{
        component: :store,
        revision: state.ledger["revision"]
      })

      storage_failure(state)
  end

  defp storage_failure(state) do
    Trace.emit(:store_failure, %{
      component: :store,
      status: :failed,
      reason: :store_write_failed,
      revision: state.ledger["revision"],
      active_count: map_size(state.active)
    })

    Enum.each(state.active, fn {_, entry} -> stop_worker(entry) end)

    {:error,
     %{
       state
       | storage_ok?: false,
         world: World.pause(state.world, state.clock.()),
         active: %{},
         runs: %{},
         previews: %{},
         visual_selections: %{},
         results: %{},
         result_order: [],
         review_candidates: %{},
         review_pending: nil,
         attention: [],
         work_result: nil,
         session: nonce()
     }}
  end

  defp reply_commit(state, ledger, reply) do
    case commit(state, ledger) do
      {:ok, next} -> {:reply, reply, schedule(next)}
      {:error, next} -> {:reply, {:error, :store_write_failed}, next}
    end
  end

  # Every completed callback passes through the same maintenance boundary. No
  # model calls in this process; the existing bounded supervised workers own IO.
  defp after_transition(before, next) do
    next =
      next
      |> cancel_attention()
      |> cancel_work_queries()
      |> settle_pending_work()
      |> collect_attention(before)
      |> collect_checkout_attention()
      |> start_attention()
      |> start_periodic_history()
      |> prune_visual_selections()
      |> revoke_task_steps()
      |> refresh_models()

    if projections_changed?(next, before) or
         (map_size(next.ledger["history_schedules"]) > 0 and
            (next.active != before.active or next.runs != before.runs or
               next.review_pending != before.review_pending or
               next.background_route != before.background_route)) do
      schedule(next)
    else
      next
    end
  end

  # Remember invalidation even if a same-timestamp task switch later restores
  # identical context. Existing unguarded operation APIs are not affected.
  defp revoke_task_steps(state) do
    invalidate = fn plan ->
      case Map.get(plan, :task_step_ref) do
        nil ->
          plan

        :invalid ->
          plan

        ref ->
          revoke_stale_step(state, plan, ref)
      end
    end

    previews =
      Map.new(state.previews, fn {id, entry} -> {id, %{entry | plan: invalidate.(entry.plan)}} end)

    runs = Map.new(state.runs, fn {id, run} -> {id, invalidate.(run)} end)
    %{state | previews: previews, runs: runs}
  end

  defp validate_background_route(_, nil), do: :ok

  defp validate_background_route(routes, id) do
    case routes[id] do
      %{mode: mode, structured?: true, client: %{model: model}} when mode in [:local, :test] ->
        if Contract.text?(model, 256), do: :ok, else: {:error, :invalid_background_route}

      _ ->
        {:error, :invalid_background_route}
    end
  end

  defp attention_public(entry) do
    %{
      "id" => entry.id,
      "project_id" => entry.project,
      "purpose" => entry.context["purpose"],
      "route" => entry.route_id,
      "evidence_ids" => Enum.map(entry.context["evidence"], & &1["id"])
    }
  end

  defp attention_entry(state, context, binding) do
    %{
      kind: :world_interpretation,
      id: context["id"],
      project: context["project_id"],
      context: context,
      binding: binding,
      epoch: state.session,
      route_id: state.background_route,
      previous_reason: nil
    }
  end

  defp attention_current?(state, entry) do
    running(state) == :ok and state.background_route == entry.route_id and
      not is_nil(entry.route_id) and entry.epoch == state.session and
      MapSet.member?(state.world.projects, entry.project) and
      Knowledge.retained?(state.ledger, entry.context) and binding_current?(state, entry.binding) and
      periodic_current?(state, entry) and work_current?(state, entry)
  end

  defp work_current?(
         %{world: %{checkout_source: source}} = state,
         %{
           context: %{"purpose" => "interpret_work", "evidence" => [anchor | _]},
           binding: {source, _, _}
         } = entry
       )
       when not is_nil(source) do
    anchor["data"]["source_id"] == source and
      World.checkout_authorized?(state.world, source, entry.project) and
      not Map.has_key?(
        state.ledger["intent"]["corrections"],
        get_in(entry.context, ["prior_interpretation", "id"])
      )
  end

  defp work_current?(
         state,
         %{
           context: %{"purpose" => "interpret_work", "evidence" => [anchor | _]},
           binding: {source, _, _}
         } = entry
       ) do
    # Foreground is a sampled historical observation, not ongoing authority.
    # Newer evidence supersedes it; disconnect/pause/route changes are checked
    # separately by the generation, session and background route guards.
    source == anchor["data"]["source_id"] and
      not is_nil(state.world.streams[source]) and
      state.world.streams[source].project_id in [nil, anchor["project_id"]] and
      not Map.has_key?(
        state.ledger["intent"]["corrections"],
        get_in(entry.context, ["prior_interpretation", "id"])
      ) and
      Knowledge.latest_work(state.ledger, anchor["project_id"], anchor["record_id"]) == anchor
  end

  defp work_current?(_, %{context: %{"purpose" => "interpret_work"}}), do: false
  defp work_current?(_, _), do: true

  defp periodic_current?(state, %{schedule_revision: revision, project: project}) do
    row = state.ledger["history_schedules"][project]

    HistorySchedule.matches?(row, state.routes[state.background_route]) and
      row["revision"] == revision
  end

  defp periodic_current?(_, _), do: true

  defp binding_current?(_, nil), do: true

  defp binding_current?(
         %{world: %{checkout_source: source}} = state,
         {source, generation, missing}
       )
       when not is_nil(source) do
    case state.world.streams[source] do
      %{generation: ^generation, missing: ^missing, last_seen_at_ms: seen}
      when not is_nil(generation) and is_integer(seen) ->
        state.clock.() - seen < state.ttl

      _ ->
        false
    end
  end

  defp binding_current?(state, {source, generation, missing}) do
    case state.world.streams[source] do
      %{generation: ^generation, missing: ^missing, session: session, last_seen_at_ms: seen}
      when not is_nil(generation) and session in [:active, :idle] and is_integer(seen) ->
        state.clock.() - seen < state.ttl

      _ ->
        false
    end
  end

  defp cancel_attention(state) do
    pending = Enum.filter(state.attention, &attention_current?(state, &1))

    last =
      Map.filter(state.attention_last, fn {{project, _}, _} ->
        MapSet.member?(state.world.projects, project)
      end)

    state = %{
      state
      | attention_last: last,
        attention_dropped: state.attention_dropped + length(state.attention) - length(pending)
    }

    invalid =
      Enum.filter(state.active, fn {_, entry} ->
        entry.kind == :world_interpretation and not attention_current?(state, entry)
      end)

    if invalid == [] do
      %{state | attention: pending}
    else
      ledger =
        Enum.reduce(invalid, state.ledger, fn {_, entry}, acc ->
          stop_worker(entry)
          Knowledge.settle(acc, entry.id, "cancelled", :context_invalidated, state.wall.())
        end)

      next = %{
        state
        | attention: pending,
          active: Map.drop(state.active, Enum.map(invalid, &elem(&1, 0)))
      }

      {persisted, next} = commit(next, ledger)

      Enum.each(invalid, fn {_, entry} ->
        Trace.emit(
          :interpretation_finished,
          Map.merge(worker_trace(entry), %{
            status: :cancelled,
            reason: :context_invalidated,
            stage: :authority_fence,
            retained: persisted == :ok
          })
        )
      end)

      next
    end
  end

  # Hosts using the independent checkout source never spend background model
  # capacity restating ordinary desktop intervals or status counts.
  defp collect_attention(%{world: %{checkout_source: source}} = state, _)
       when not is_nil(source),
       do: state

  defp collect_attention(%{background_route: nil} = state, _), do: state

  defp collect_attention(%{ledger: ledger} = state, %{ledger: before}) when ledger == before,
    do: state

  defp collect_attention(state, before) do
    if running(state) == :ok and state.background_route == before.background_route and
         state.session == before.session do
      old_episodes = MapSet.new(before.ledger["episodes"], & &1["id"])

      episodes =
        episode_candidates(state, old_episodes, before)

      old_work = MapSet.new(before.ledger["work_samples"], & &1["id"])

      new_work_projects =
        for row <- state.ledger["work_samples"],
            not MapSet.member?(old_work, row["id"]),
            into: MapSet.new(),
            do: row["project_id"]

      old_scans = MapSet.new(before.ledger["scan_history"], & &1["id"])

      scans =
        for row <- Enum.reverse(state.ledger["scan_history"]),
            not MapSet.member?(old_scans, row["id"]),
            not MapSet.member?(new_work_projects, row["project_id"]),
            do:
              attention_entry(
                state,
                Knowledge.scan_context(row, state.ledger["scan_history"]),
                nil
              )

      resources =
        for {id, row} <- state.ledger["resources"],
            evidence = row["excerpt"],
            not is_nil(evidence),
            get_in(before.ledger, ["resources", id, "excerpt"]) != evidence,
            do: attention_entry(state, Knowledge.resource_context(evidence), nil)

      work =
        changed_samples(state, old_work)

      Enum.reduce(work ++ episodes ++ scans ++ resources, state, &enqueue_attention(&2, &1))
    else
      state
    end
  end

  # Metadata-only target status is read from the durable ledger, not the
  # bounded event ring or the newest three commentary records.
  defp checkout_target_coverage(state, project) do
    source = state.world.checkout_source
    route = state.routes[state.background_route]
    coverage = Knowledge.checkout_coverage(state.ledger, project, source, route, state.wall.())
    stream = state.world.streams[source]

    scheduler =
      cond do
        not state.storage_ok? -> :store_unavailable
        state.world.mode == :paused -> :paused
        is_nil(route) -> :route_unavailable
        is_nil(stream) -> :source_disconnected
        not World.checkout_authorized?(state.world, source, project) -> :not_authorized
        not binding_current?(state, {source, stream.generation, stream.missing}) -> :source_stale
        not background_slot?(state) -> :busy
        true -> :available
      end

    queued = MapSet.new(state.attention, & &1.context["anchor_id"])

    active =
      state.active
      |> Map.values()
      |> Enum.filter(&(&1.kind == :world_interpretation))
      |> MapSet.new(& &1.context["anchor_id"])

    pages =
      Enum.map(coverage["page_states"], fn page ->
        page
        |> Map.put("queued", MapSet.member?(queued, page["anchor"]))
        |> Map.put("active", MapSet.member?(active, page["anchor"]))
      end)

    cooldown =
      checkout_cooldown(state, project)

    coverage
    |> Map.put("scheduler", Atom.to_string(scheduler))
    |> Map.put("cooldown_ms", cooldown)
    |> Map.put("queue_depth", length(state.attention))
    |> Map.put("active_count", map_size(state.active))
    |> Map.put("page_states", pages)
  end

  # Recover semantic eligibility from durable evidence even when no new row
  # was inserted (route recovery, process restart, or a previously full queue).
  # Build one context per project at a time so it can include settled history.
  defp collect_checkout_attention(state) do
    source = state.world.checkout_source
    stream = state.world.streams[source]
    route = state.routes[state.background_route]

    if source && stream && route && running(state) == :ok do
      binding = {source, stream.generation, stream.missing}

      collect_bound_checkout(state, binding, source, route)
    else
      state
    end
  end

  defp enqueue_attention(state, entry) do
    cond do
      not attention_current?(state, entry) ->
        state

      Map.has_key?(state.ledger["world_knowledge"], entry.id) ->
        state

      Enum.any?(state.attention, &(&1.id == entry.id)) ->
        state

      Enum.any?(state.attention, &(attention_coalesce_key(&1) == attention_coalesce_key(entry))) ->
        queue =
          Enum.reject(
            state.attention,
            &(attention_coalesce_key(&1) == attention_coalesce_key(entry))
          )

        %{state | attention: queue ++ [entry], attention_dropped: state.attention_dropped + 1}

      length(state.attention) >= @attention_limit ->
        %{state | attention_dropped: state.attention_dropped + 1}

      true ->
        %{state | attention: state.attention ++ [entry]}
    end
  end

  defp attention_key(entry), do: {entry.project, entry.context["purpose"]}

  defp attention_coalesce_key(
         %{context: %{"purpose" => purpose, "evidence" => [anchor | _]}} = entry
       )
       when purpose in ["interpret_resource", "interpret_work"],
       do: {entry.project, purpose, anchor["record_id"]}

  defp attention_coalesce_key(entry), do: attention_key(entry)

  defp attention_delay(state, entry, now) do
    case state.attention_last[attention_key(entry)] do
      nil ->
        0

      last ->
        cooldown =
          if entry.context["purpose"] == "interpret_work", do: 5_000, else: @attention_cooldown

        max(0, last + cooldown - now)
    end
  end

  defp background_slot?(state) do
    running(state) == :ok and map_size(state.active) == 0 and map_size(state.runs) == 0 and
      is_nil(state.review_pending) and is_nil(state.work_result)
  end

  # Explicit host requests are not put in a volatile queue. Admit and commit
  # through the same single background slot, or tell the host to retry later.
  defp start_history_summary(state, context) do
    entry = attention_entry(state, context, nil)

    cond do
      not background_slot?(state) or state.attention != [] ->
        {:reply, {:error, :work_in_progress}, state}

      attention_delay(state, entry, state.clock.()) > 0 ->
        {:reply, {:error, :history_summary_cooldown}, state}

      true ->
        next = start_attention(%{state | attention: [entry]})

        case next.ledger["world_knowledge"][entry.id] do
          nil ->
            {:reply, {:error, :history_summary_unavailable}, next}

          record ->
            {:reply, {:ok, Knowledge.public_record(next.ledger, record)}, schedule(next)}
        end
    end
  end

  defp start_attention(%{attention: []} = state), do: state

  defp start_attention(state) do
    now = state.clock.()
    # Do not start background work in front of already admitted manual work.
    index =
      if background_slot?(state),
        do: Enum.find_index(state.attention, &(attention_delay(state, &1, now) == 0))

    if is_nil(index) do
      state
    else
      {entry, rest} = List.pop_at(state.attention, index)
      state = %{state | attention: rest}
      route = state.routes[entry.route_id]

      if attention_current?(state, entry) do
        # The durable row is replaced at retry admission. Capture only its
        # safe failure category, not a rejected model payload.
        previous_reason = get_in(state.ledger, ["world_knowledge", entry.id, "reason"])
        entry = Map.put(entry, :previous_reason, previous_reason)

        launch_interpretation(state, entry, route, now)
      else
        start_attention(state)
      end
    end
  end

  defp launch_attention(state, entry, route, now) do
    next = %{state | attention_last: Map.put(state.attention_last, attention_key(entry), now)}

    start_worker(next, entry, @interpret_timeout, fn ->
      Cognition.interpret(route, entry.context, entry.previous_reason)
    end)
  end

  defp history_schedule_public(_, nil), do: nil

  defp history_schedule_public(state, row) do
    status =
      cond do
        not row["enabled"] ->
          "disabled"

        not state.storage_ok? ->
          "store_unavailable"

        state.world.mode == :paused ->
          "paused"

        not HistorySchedule.matches?(row, state.routes[state.background_route]) ->
          "route_unselected"

        is_nil(row["next_due_at_ms"]) ->
          "time_exhausted"

        true ->
          "armed"
      end

    record = state.ledger["world_knowledge"][row["last_summary_id"]]
    outcome = if record, do: Knowledge.public_record(state.ledger, record)["status"], else: nil
    Map.merge(row, %{"status" => status, "last_summary_status" => outcome})
  end

  defp periodic_candidates(state) do
    if map_size(state.ledger["history_schedules"]) > 0 and background_slot?(state) and
         state.attention == [] and not is_nil(state.background_route) do
      route = state.routes[state.background_route]
      now = state.clock.()
      wall = state.wall.()

      for {project, row} <- state.ledger["history_schedules"],
          MapSet.member?(state.world.projects, project),
          HistorySchedule.matches?(row, route),
          is_integer(row["next_due_at_ms"]) do
        cooldown =
          history_due?(state, project, now)

        {max(cooldown, max(0, row["next_due_at_ms"] - wall)), row}
      end
    else
      []
    end
  end

  # No catch-up queue. A due period is evaluated once at the current wall time.
  # Admission and cursor advancement share one durable commit before worker IO.
  defp start_periodic_history(state) do
    due =
      state
      |> periodic_candidates()
      |> Enum.filter(fn {delay, _} -> delay == 0 end)
      |> Enum.min_by(fn {_, row} -> {row["next_due_at_ms"], row["project_id"]} end, fn -> nil end)

    case due do
      nil ->
        state

      {_, row} ->
        now = state.wall.()

        if now < row["next_due_at_ms"] do
          state
        else
          evaluate_periodic_history(state, row, now)
        end
    end
  end

  defp evaluate_periodic_history(state, row, now) do
    case HistorySchedule.evaluate(state.ledger, row, now) do
      {:skip, ledger} ->
        {_, next} = commit(state, ledger)
        next

      {:admit, context} ->
        entry = Map.put(attention_entry(state, context, nil), :schedule_revision, row["revision"])
        route = state.routes[entry.route_id]

        case Knowledge.start(state.ledger, context, route, now) do
          {:ok, ledger} ->
            ledger = HistorySchedule.advance(ledger, row, now, "admitted", entry.id)

            commit_history_attempt(state, ledger, entry, route)

          {:error, _} ->
            ledger = HistorySchedule.advance(state.ledger, row, now, "unavailable", nil)
            {_, next} = commit(state, ledger)
            next
        end
    end
  end

  defp refresh_models(state) do
    now = state.wall.()

    key =
      if state.storage_ok?,
        do: WorldModel.change_key(state.ledger, state.world, now),
        else: :unavailable

    if key == state.model_key do
      state
    else
      scope_keys =
        if state.storage_ok?, do: WorldModel.scope_keys(state.ledger, state.world, now), else: %{}

      models =
        collect_scope_models(scope_keys, state, now)

      ids = Enum.sort(Enum.uniq(Map.keys(state.models) ++ Map.keys(models)))

      next =
        Enum.reduce(ids, state, fn project, acc ->
          old = state.models[project]["semantic_revision"]
          current = models[project]["semantic_revision"]

          record_model_change(old, current, acc, project)
        end)

      %{next | models: models, model_key: key, model_scope_keys: scope_keys}
    end
  end

  defp prune_visual_selections(state) do
    now = state.clock.()

    selections =
      Map.filter(state.visual_selections, fn {_, entry} ->
        state.storage_ok? and VisualSelection.current?(entry, state.world, state.ledger, now)
      end)

    %{state | visual_selections: selections}
  end

  defp maintenance(state) do
    now = state.clock.()
    state = %{state | previews: Map.reject(state.previews, fn {_, p} -> p.expires <= now end)}

    if running(state) == :ok do
      case update_world(state, World.expire(state.world, now, state.ttl)) do
        {:ok, next} ->
          commit_due_timers(next)

        {:error, next} ->
          next
      end
    else
      state
    end
  end

  defp schedule(state) do
    if state.tick, do: Process.cancel_timer(elem(state.tick, 0))

    if running(state) == :ok do
      now = state.clock.()
      due = Ledger.next_due(state.ledger)

      attention_delays =
        if background_slot?(state),
          do: Enum.map(state.attention, &attention_delay(state, &1, now)),
          else: []

      delays =
        [30_000] ++
          if(state.work_result, do: [max(0, state.work_result.entry.deadline - now)], else: []) ++
          attention_delays ++
          Enum.map(periodic_candidates(state), &elem(&1, 0)) ++
          if(due, do: [max(0, due - state.wall.())], else: []) ++
          stream_deadlines(state, now) ++
          for(
            {_, s} <- state.world.streams,
            is_integer(s.resource_seen_at_ms),
            do: max(0, s.resource_seen_at_ms + state.ttl - now)
          ) ++
          Enum.map(state.visual_selections, fn {_, entry} -> max(0, entry.expires - now) end) ++
          for {_, p} <- state.previews, do: max(0, p.expires - now)

      token = make_ref()
      timer = Process.send_after(self(), {:tick, token}, Enum.min(delays))
      %{state | tick: {timer, token}}
    else
      %{state | tick: nil}
    end
  end

  defp respond({:ok, reply, next}, _), do: {:reply, {:ok, reply}, schedule(next)}
  defp respond({:error, reason, next}, _), do: {:reply, {:error, reason}, next}
  defp respond(error, state), do: {:reply, error, state}

  defp external_id?(id),
    do:
      Contract.id?(id) and not String.starts_with?(id, ["step-", "sim-"]) and
        not Ledger.managed_namespace?(id)

  defp nonce, do: Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)

  defp project_startup_models(next) do
    startup_step(:model_projection, fn ->
      {:ok, next |> refresh_models() |> schedule()}
    end)
  end

  defp commit_world_change(world, state) do
    if world == state.world,
      do: {:reply, :ok, state},
      else: world_reply(state, world, :ok)
  end

  defp validate_memory_options(opts) do
    (Keyword.keyword?(opts) and
       Enum.all?(Keyword.keys(opts), &(&1 in [:kind, :term, :before, :limit]))) ||
      {:error, :invalid_memory_query}
  end

  defp answer_from_packet(packet, route, state, next, entry, question, prior) do
    if (packet != [] and route) && route.mode in [:local, :test] && route.structured? &&
         map_size(state.active) < @max_runs do
      start_worker(next, entry, @interpret_timeout, fn ->
        Cognition.answer_work(route, question, packet, prior)
      end)
    else
      settle_worker(next, entry, {:error, :local_answer_unavailable})
    end
  end

  defp project_model(limit, state, project) do
    if limit == 16, do: state.models[project], else: world_model(state, project, limit)
  end

  defp frame_disposition(reason, frame, state, project, token, now) do
    if reason do
      Map.merge(frame, %{
        "disposition" => "clear",
        "reason" => reason,
        "token" => nil,
        "view" => nil
      })
    else
      view = Map.fetch!(state.models, project)

      current = frame_token(state, project, view)

      if token == current do
        Map.merge(frame, %{"disposition" => "unchanged", "token" => current, "view" => nil})
      else
        view =
          view
          |> Map.put("as_of_ms", now)
          |> Map.put("ledger_revision", state.ledger["revision"])

        Map.merge(frame, %{"disposition" => "replace", "token" => current, "view" => view})
      end
    end
  end

  defp select_background_route(route_id, state) do
    if route_id == state.background_route do
      {:reply, :ok, state}
    else
      next = cancel_attention(%{state | background_route: route_id, attention_last: %{}})
      {:reply, if(next.storage_ok?, do: :ok, else: {:error, :store_write_failed}), next}
    end
  end

  defp read_stored_range(state, project, from, until_ms, limit) do
    case Jarvis.Store.SQLite.work_range(
           state.store_ref,
           state.ledger["revision"],
           project,
           from,
           until_ms,
           limit
         ) do
      {:ok, selection} ->
        History.project(state.ledger, project, from, until_ms, limit, selection)

      error ->
        error
    end
  end

  defp commit_intent_change(state, project, ledger, value) do
    if Intent.context(state.ledger, project) == Intent.context(ledger, project) do
      reply_commit(state, ledger, {:ok, value})
    else
      world = World.cut_context(state.world, project, state.clock.())

      case update_world(state, world, ledger) do
        {:ok, next} -> {:reply, {:ok, value}, schedule(next)}
        {:error, next} -> {:reply, {:error, :store_write_failed}, next}
      end
    end
  end

  defp cancel_jobs(ids, jobs) do
    Enum.reduce(ids, jobs, fn job_id, acc ->
      Map.update!(
        acc,
        job_id,
        &(Map.take(&1, ~w(id digest intent status)) |> Map.put("status", "deleted"))
      )
    end)
  end

  defp retire_project_jobs(jobs, project) do
    Map.new(jobs, fn {id, job} ->
      if job["project_id"] == project,
        do:
          {id,
           Map.take(job, ~w(id digest intent status managed_read))
           |> Map.put("status", "deleted")},
        else: {id, job}
    end)
  end

  defp resolve_anchor(row, state, project) do
    case WorkMemory.anchor(row) do
      %{"id" => id} ->
        case memory_record(state, project, "work", id) do
          {:ok, evidence} -> [evidence]
          _ -> []
        end

      _ ->
        []
    end
  end

  defp normalize_recipe(args, project, capability, version) do
    with {:ok, recipe} <- Workflow.validate(args["recipe"], project) do
      {:ok,
       %{
         "capability" => capability,
         "version" => version,
         "args" => Map.put(args, "recipe", recipe)
       }}
    end
  end

  defp commit_confirmation(next, ledger, id, entry) do
    case commit(next, ledger) do
      {:ok, next} ->
        next = dispatch(next, id, entry.plan)
        {:ok, %{operation_id: id, status: :accepted}, next}

      {:error, next} ->
        {:error, :store_write_failed, next}
    end
  end

  defp resource_read_running?(state, args) do
    Enum.any?(state.runs, fn {_, run} ->
      Enum.any?(run.steps, fn step ->
        step["capability"] == "resource.read" and step["args"] == args
      end)
    end)
  end

  defp advance_run(state, id, run) do
    cond do
      Enum.any?(state.active, fn {_, a} -> a.id == id end) ->
        state

      authorize_project(state, run.project) != :ok or run.session != state.session ->
        finish_run(state, id, "cancelled")

      not run_current?(state, run) ->
        finish_run(state, id, "failed")

      run.index >= length(run.steps) ->
        finish_run(state, id, if(run.simulated?, do: "simulated", else: "verified"))

      scan_step?(run, state) ->
        finish_run(state, id, "failed")

      true ->
        execute_step(state, id, run, Enum.at(run.steps, run.index))
    end
  end

  defp commit_step(state, ledger, run, args, step_id, id) do
    case commit(state, ledger) do
      {:ok, next} ->
        {module, config} = next.executor
        task_context = Intent.context(next.ledger, run.project)

        work = fn ->
          execute_read_step(module, run, args, step_id, config)
        end

        entry = %{
          kind: :resource_read,
          id: id,
          step_id: step_id,
          project: run.project,
          args: args,
          task_context: task_context
        }

        start_worker(next, entry, @scan_timeout, work)

      {:error, next} ->
        next
    end
  end

  defp worker_failure_status(result) do
    if result in [{:error, :deadline_elapsed}, {:error, :worker_failed}],
      do: "uncertain",
      else: "failed"
  end

  defp settle_scan(result, state, entry) do
    case result do
      {:ok, facts} ->
        case Ledger.scan(state.ledger, entry.project, facts, state.wall.()) do
          {:ok, ledger} -> {ledger, true}
          _ -> {Ledger.mark_scan_stale(state.ledger, entry.project), false}
        end

      _ ->
        {Ledger.mark_scan_stale(state.ledger, entry.project), false}
    end
  end

  defp validate_interpretation(entry, candidate) do
    case WorldModel.Interpretation.validate_result(entry.context, candidate) do
      {:ok, validated} -> {"accepted", validated}
      _ -> {"failed", :invalid_interpretation}
    end
  end

  defp cancel_entries(entries) do
    if Enum.any?(entries, fn {_, e} -> Map.get(e, :review?, false) end),
      do: "cancelled",
      else: "uncertain"
  end

  defp build_review(scope, state, project, route_id, id, note) do
    evidence = Review.evidence(scope, recall(state, project))

    route =
      case if(route_id,
             do: select_route(state, route_id),
             else: {:error, :no_selected_model}
           ) do
        {:ok, %{mode: mode} = r} when mode in [:local, :test] -> r
        _ -> nil
      end

    entry = %{
      id: id,
      project: project,
      scope: scope,
      review?: true,
      kind: :cognition,
      epoch: state.session,
      route_id: route && route.id,
      note: note
    }

    case Ledger.reserve(state.ledger, id, id, "session.review", project, state.wall.()) do
      {:ok, ledger} ->
        ledger =
          update_in(
            ledger,
            ["jobs", id],
            &Map.merge(&1, %{
              "scope" => scope,
              "evidence" => evidence,
              "route_id" => entry.route_id
            })
          )

        case commit(state, ledger) do
          {:ok, next} ->
            next = enqueue_review(next, entry)
            {:ok, Ledger.job(next.ledger, id), next}

          {:error, next} ->
            {:error, :store_write_failed, next}
        end

      error ->
        error
    end
  end

  defp replace_pending_review(state) do
    if state.review_pending do
      case commit(
             state,
             Ledger.settle(state.ledger, state.review_pending.id, "skipped", state.wall.())
           ) do
        {_, next} -> next
      end
    else
      state
    end
  end

  defp maybe_scan_review(next, entry) do
    if next.executor && next.auto_scan? && MapSet.member?(next.enabled, "project.scan") &&
         not Enum.any?(next.active, fn {_, a} ->
           a.kind == :scan and a.project == entry.project
         end) do
      {module, config} = next.executor

      start_worker(next, Map.put(entry, :phase, :scan), 15_000, fn ->
        module.scan(entry.project, entry.id, config)
      end)
    else
      start_review_model(next, entry)
    end
  end

  defp forget_review_jobs(jobs, project) do
    Map.new(jobs, fn {id, job} ->
      if job["type"] == "session.review" and job["project_id"] == project,
        do: {id, Map.take(job, ~w(id digest intent status)) |> Map.put("status", "deleted")},
        else: {id, job}
    end)
  end

  defp active_review_status(state, job) do
    Enum.find_value(state.active, fn {_, e} ->
      if e.id == job["id"] and Map.get(e, :review?, false), do: e
    end) ||
      if state.review_pending && state.review_pending.id == job["id"],
        do: state.review_pending
  end

  defp apply_sample(data, outcome, kind, obs, next) do
    sample = observation_sample(data)
    sample = if is_map(sample), do: sample, else: %{}
    coverage = Map.get(sample, "coverage") || %{}
    coverage = if is_map(coverage), do: coverage, else: %{}

    Trace.emit(
      :checkout_admission,
      Map.merge(Trace.outcome(outcome), %{
        component: :runtime,
        kind: kind,
        project: if(is_map(data), do: Map.get(data, :project_id)),
        generation: obs.generation,
        sequence: obs.sequence,
        commit: Map.get(sample, "commit"),
        parent: Map.get(sample, "parent"),
        offset: Map.get(coverage, "offset"),
        remaining: Map.get(coverage, "remaining"),
        revision: next.ledger["revision"],
        frontier: if(is_map(data), do: Map.get(data, :previous)),
        base: if(is_map(data), do: Map.get(data, :base)),
        head: if(is_map(data), do: Map.get(data, :head))
      })
    )

    trace_reconciliation(kind, outcome, data, obs, next)
  end

  defp restore_evidence(row, refs, restored, state, project) do
    Enum.reduce(row["context"]["evidence"], refs, fn e, acc ->
      if e["kind"] == "work_sample" and e not in restored["work_samples"] and
           Jarvis.Store.SQLite.cold_record(
             state.store_ref,
             state.ledger["revision"],
             project,
             "work",
             e["id"]
           ) == {:ok, e}, do: Map.put(acc, e["id"], project), else: acc
    end)
  end

  defp update_boundary(prior, marker_id, stop, id, stream, start, state) do
    if prior && prior["id"] == marker_id && stop - prior["ended_at_ms"] < 5_000 do
      prior
    else
      %{
        "id" => marker_id,
        "source_id" => id,
        "project_id" => stream.project_id,
        "started_at_ms" => start,
        "ended_at_ms" => stop,
        "duration_ms" => max(0, stream.last_seen_at_ms - stream.started_at_ms),
        "reason" => "incomplete"
      }
      |> Intent.attach(state.ledger, stream.project_id)
    end
  end

  defp update_ledger(state, ledger) do
    if state.ledger["jobs"] != ledger["jobs"] or
         state.ledger["resources"] != ledger["resources"],
       do: Ledger.compact_reads(ledger),
       else: ledger
  end

  defp projections_changed?(next, before) do
    next.visual_selections != before.visual_selections or
      next.attention != before.attention or next.work_result != before.work_result or
      (next.attention != [] and next.active != before.active) or
      next.ledger["history_schedules"] != before.ledger["history_schedules"]
  end

  defp revoke_stale_step(state, plan, ref) do
    if TaskSteps.check(state.ledger, plan.project, ref) == :ok,
      do: plan,
      else: Map.put(plan, :task_step_ref, :invalid)
  end

  defp episode_candidates(state, old_episodes, before) do
    for row <- Enum.reverse(state.ledger["episodes"]),
        not MapSet.member?(old_episodes, row["id"]),
        row["reason"] in ~w(idle session_inactive workspace_changed task_changed),
        row["duration_ms"] >= @min_episode_ms,
        not Enum.any?(state.ledger["work_samples"], fn sample ->
          sample["project_id"] == row["project_id"] and
            sample["observed_at_ms"] >= row["started_at_ms"] and
            sample["observed_at_ms"] <= row["ended_at_ms"]
        end),
        source = row["source_id"],
        stream = state.world.streams[source],
        previous = before.world.streams[source],
        not is_nil(stream) and not is_nil(previous),
        stream.generation == previous.generation and stream.missing == previous.missing,
        binding = {source, stream.generation, stream.missing},
        binding_current?(state, binding),
        do: attention_entry(state, Knowledge.episode_context(row), binding)
  end

  defp checkout_cooldown(state, project) do
    case state.attention_last[{project, "interpret_work"}] do
      nil -> 0
      last -> max(0, last + 5_000 - state.clock.())
    end
  end

  defp collect_candidate(row, chosen, acc, state, route, binding, entries) do
    project = row["project_id"]

    if MapSet.member?(chosen, project) do
      acc
    else
      case Knowledge.checkout_candidate(state.ledger, row, route, state.wall.()) do
        nil ->
          acc

        context ->
          {MapSet.put(chosen, project), [attention_entry(state, context, binding) | entries]}
      end
    end
  end

  defp launch_interpretation(state, entry, route, now) do
    case Knowledge.start(state.ledger, entry.context, route, state.wall.()) do
      {:ok, ledger} ->
        case commit(state, ledger) do
          {:ok, next} ->
            launch_attention(next, entry, route, now)

          {:error, next} ->
            next
        end

      {:error, reason} ->
        Trace.emit(
          :interpretation_admission,
          Map.merge(worker_trace(entry), %{
            status: :error,
            reason: reason,
            stage: :ledger_admission
          })
        )

        start_attention(%{state | attention_dropped: state.attention_dropped + 1})
    end
  end

  defp history_due?(state, project, now) do
    case state.attention_last[{project, "summarize_history"}] do
      nil -> 0
      last -> max(0, last + @attention_cooldown - now)
    end
  end

  defp commit_history_attempt(state, ledger, entry, route) do
    case commit(state, ledger) do
      {:ok, next} -> launch_attention(next, entry, route, state.clock.())
      {:error, next} -> next
    end
  end

  defp record_model_change(old, current, acc, project) do
    if old == current do
      acc
    else
      cursor = acc.change_cursor + 1

      change = %{
        "cursor" => cursor,
        "project_id" => project,
        "semantic_revision" => current,
        "kind" => if(is_nil(current), do: "removed", else: "updated")
      }

      %{
        acc
        | change_cursor: cursor,
          changes: Enum.take([change | acc.changes], @change_limit)
      }
    end
  end

  defp commit_due_timers(next) do
    case commit(next, Ledger.fire_due(next.ledger, next.wall.())) do
      {_, final} -> final
    end
  end

  defp stream_deadlines(state, now) do
    for(
      {_, s} <- state.world.streams,
      s.generation && is_integer(s.last_seen_at_ms),
      do: max(0, s.last_seen_at_ms + state.ttl - now)
    )
  end

  defp commit_initial(state, initial) do
    startup_step(:startup_commit, fn -> commit(state, initial) end)
  end

  defp report_checkout_change(world, state, owner, projects) do
    if world != state.world or is_nil(owner) do
      Trace.emit(:checkout_authority, %{
        component: :runtime,
        status: :configured,
        project_count: length(projects)
      })
    end
  end

  defp prior_answer(state, owner, projects) do
    Enum.find_value(state.work_answer_order, fn key ->
      case state.work_answers[key] do
        %{
          owner: ^owner,
          projects: ^projects,
          answer: %{"status" => "answered"},
          question: previous
        } ->
          previous

        _ ->
          nil
      end
    end)
  end

  defp cancel_related_jobs(ids, state) do
    Enum.reduce(ids, state, fn job_id, acc ->
      case cancel_job(acc, job_id) do
        {_, next} -> next
        :unknown -> acc
      end
    end)
  end

  defp remove_project_records(acc, collection, project) do
    update_in(acc, [collection], fn rows ->
      Map.reject(rows, fn {_, row} -> row["project_id"] == project end)
    end)
  end

  defp hydrate_packet(pages, state, project, works, interpretations) do
    if Enum.all?(pages, fn {_, result} -> match?({:ok, _}, result) end) do
      w = for {"work", {:ok, page}} <- pages, row <- page["records"], do: row

      i =
        for {"interpretation", {:ok, page}} <- pages,
            row <- page["records"],
            do: Map.delete(row, "user_correction")

      # Original anchor from a cold accepted context must remain independently
      # addressable or be explicitly a frozen-only historical observation.
      originals =
        i
        |> Enum.uniq_by(& &1["context"]["anchor_id"])
        |> Enum.flat_map(fn row ->
          resolve_anchor(row, state, project)
        end)

      {:cont, {:ok, works ++ w ++ originals, interpretations ++ i}}
    else
      {:halt, {:error, :history_recall_unavailable}}
    end
  end

  defp commit_scan_step(state, ledger, run, step_id, id) do
    case commit(state, ledger) do
      {:ok, next} ->
        {module, config} = next.executor

        work = fn ->
          run_scan(module, run, step_id, config)
        end

        start_worker(
          next,
          %{kind: :scan, id: id, step_id: step_id, project: run.project},
          @scan_timeout,
          work
        )

      {:error, next} ->
        next
    end
  end

  defp settle_cancelled_jobs(entries, state) do
    Enum.reduce(entries, state.ledger, fn {_, entry}, acc ->
      stop_worker(entry)

      if entry.kind == :scan,
        do:
          acc
          |> Ledger.mark_scan_stale(entry.project)
          |> Ledger.settle(entry.step_id, "uncertain", state.wall.()),
        else: acc
    end)
  end

  defp build_review_card(scope, job, state, projection) do
    if scope do
      result = if job, do: state.results[job["id"]], else: nil
      evidence = if job, do: job["evidence"], else: Review.evidence(scope, projection)

      entry =
        if job do
          active_review_status(state, job)
        end

      evidence =
        review_evidence(state, result, entry, evidence)

      status =
        review_status(job, result)

      %{
        "version" => 1,
        "scope" => scope,
        "evidence" => evidence,
        "deterministic" => Review.deterministic(scope, evidence),
        "job" => job && Map.take(job, ~w(id status reason route_id)),
        "status" => status,
        "result" => result && result["review"],
        "checkpoint" => projection["checkpoint"]
      }
    else
      %{
        "version" => 1,
        "scope" => nil,
        "status" => "no_session",
        "checkpoint" => projection["checkpoint"]
      }
    end
  end

  defp restore_archive_refs(rows, restored, state, project) do
    Enum.reduce(rows, restored["archive_refs"], fn
      {"interpretation", row}, refs ->
        restore_evidence(row, refs, restored, state, project)

      _, refs ->
        refs
    end)
  end

  defp committed_store(result, state, next) do
    case result do
      {:ok, store_ref} ->
        :telemetry.execute([:jarvis, :ledger, :committed], %{revision: next["revision"]}, %{
          instance: self()
        })

        {:ok, %{state | ledger: next, store_ref: store_ref}}

      _ ->
        storage_failure(state)
    end
  end

  defp changed_samples(state, old_work) do
    for row <- state.ledger["work_samples"],
        not MapSet.member?(old_work, row["id"]),
        row == Knowledge.latest_work(state.ledger, row["project_id"], row["record_id"]),
        source = row["data"]["source_id"],
        stream = state.world.streams[source],
        not is_nil(stream),
        stream.project_id == row["project_id"] and
          stream.application == row["data"]["application"],
        stream.session == :active and stream.engaged == true,
        binding = {source, stream.generation, stream.missing},
        binding_current?(state, binding),
        do: attention_entry(state, Knowledge.work_context(row, state.ledger), binding)
  end

  defp schedule_checkout(candidates, state) do
    Enum.reduce(candidates, state, fn entry, acc ->
      if length(acc.attention) < @attention_limit and attention_current?(acc, entry) do
        Trace.emit(
          :interpretation_queued,
          Map.put(worker_trace(entry), :queue_depth, length(acc.attention) + 1)
        )

        %{acc | attention: acc.attention ++ [entry]}
      else
        acc
      end
    end)
  end

  defp collect_scope_models(scope_keys, state, now) do
    Map.new(scope_keys, fn {project, scope_key} ->
      if state.model_scope_keys[project] == scope_key and Map.has_key?(state.models, project) do
        {project, state.models[project]}
      else
        view =
          WorldModel.project(
            state.ledger,
            state.world,
            project,
            now,
            state.anchor_mono,
            state.anchor_wall,
            16
          )

        {project, Map.put(view, "semantic_revision", WorldModel.semantic_revision(view))}
      end
    end)
  end

  defp scan_step?(run, state) do
    Enum.at(run.steps, run.index)["capability"] == "project.scan" and
      Enum.any?(state.active, fn {_, a} ->
        a.kind == :scan and a.project == run.project
      end)
  end

  defp execute_read_step(module, run, args, step_id, config) do
    case module.read_resource(
           run.project,
           args["resource_id"],
           args["revision"],
           step_id,
           config
         ) do
      {:ok, result} ->
        if Resources.valid_result?(result, args["revision"]),
          do: {:ok, result},
          else: {:error, :invalid_resource_result}

      _ ->
        {:error, :resource_read_failed}
    end
  end

  defp observation_sample(data) do
    if is_map(data), do: Map.get(data, :sample) || %{}, else: %{}
  end

  defp collect_bound_checkout(state, binding, source, route) do
    if binding_current?(state, binding) do
      busy = state.attention ++ Map.values(state.active)

      candidates =
        state.ledger["work_samples"]
        |> Enum.reverse()
        |> Enum.filter(fn row ->
          row["data"]["source_id"] == source and Knowledge.semantic_work?(row) and
            World.checkout_authorized?(state.world, source, row["project_id"])
        end)
        |> Enum.reject(fn row ->
          Enum.any?(
            busy,
            &(&1.kind == :world_interpretation and &1.project == row["project_id"])
          )
        end)
        |> Enum.sort_by(&Knowledge.checkout_attention_priority(state.ledger, &1))
        |> Enum.reduce({MapSet.new(), []}, fn row, {chosen, entries} = acc ->
          collect_candidate(row, chosen, acc, state, route, binding, entries)
        end)
        |> elem(1)
        |> Enum.reverse()

      schedule_checkout(candidates, state)
    else
      state
    end
  end

  defp trace_reconciliation(kind, outcome, data, obs, next) do
    if kind == :checkout_reconcile and outcome == :ok do
      Trace.emit(:history_reconciled, %{
        component: :runtime,
        project: data.project_id,
        frontier: data.previous,
        base: data.base,
        head: data.head,
        generation: obs.generation,
        sequence: obs.sequence,
        revision: next.ledger["revision"],
        retained: true
      })
    end
  end

  defp run_scan(module, run, step_id, config) do
    case module.scan(run.project, step_id, config) do
      {:ok, facts} ->
        if Ledger.valid_scan?(facts),
          do: {:ok, facts},
          else: {:error, :invalid_scan_result}

      _ ->
        {:error, :scan_failed}
    end
  end

  defp review_status(job, result) do
    cond do
      is_nil(job) -> "not_requested"
      job["status"] == "completed" and is_nil(result) -> "unavailable"
      true -> job["status"]
    end
  end

  defp execute_reserved(state, ledger, run, id, step_id, step, now) do
    capability = step["capability"]

    case capability do
      "project.scan" ->
        ledger =
          ledger
          |> put_in(["jobs", step_id, "status"], "running")
          |> put_in(["jobs", id, "step"], run.index)

        commit_scan_step(state, ledger, run, step_id, id)

      "resource.read" ->
        args = step["args"]
        ledger = put_in(ledger, ["jobs", step_id, "status"], "running")

        commit_step(state, ledger, run, args, step_id, id)

      "project.verify" ->
        step_success(state, ledger, id, step_id, run, "simulated")

      "workflow.draft" ->
        settle_step(
          save_recipe(ledger, run, step["args"]["recipe"], step_id, now),
          state,
          ledger,
          id,
          step_id,
          run
        )

      _ ->
        settle_step(
          Ledger.record(ledger, capability, step["args"], step_id, now),
          state,
          ledger,
          id,
          step_id,
          run
        )
    end
  end

  defp run_current?(state, run) do
    revision_current(state, run.recipe_ref) == :ok and revision_current(state, run.edit) == :ok and
      Acquisition.check(state.ledger, run.project, Map.get(run, :question_ref)) == :ok and
      TaskSteps.check(state.ledger, run.project, Map.get(run, :task_step_ref)) == :ok
  end

  defp review_evidence(state, result, entry, evidence) do
    cond do
      result -> result["evidence"]
      entry -> volatile_evidence(state, entry)
      true -> evidence
    end
  end

  defp settle_step(result, state, ledger, id, step_id, run) do
    case result do
      {:ok, ledger} -> step_success(state, ledger, id, step_id, run, "verified")
      _ -> step_failure(state, ledger, id, step_id, "failed")
    end
  end
end
