defmodule Jarvis.Runtime do
  @moduledoc false
  use GenServer
  alias Jarvis.{Capability, Command, Contract}
  alias Jarvis.Core.{Ledger, Policy, Workflow, World}
  alias Jarvis.Cognition
  alias Jarvis.Cognition.{Request, Route}

  @approval_ms 60_000
  @max_previews 32
  @max_runs 4
  @max_results 32
  @scan_timeout 15_000
  @policy_version 1

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, Keyword.take(opts, [:name]))

  @impl true
  def init(opts) do
    Process.flag(:sensitive, true)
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
         {:ok, world} <- World.new(opts),
         {:ok, store_ref} <- store.open(config),
         {:ok, ledger} <- store.load(store_ref),
         true <- Ledger.valid?(ledger),
         true <- ledger["profile"] in [nil, profile],
         {:ok, workers} <- Task.Supervisor.start_link(max_children: @max_runs) do
      now = wall.()

      initial =
        Enum.reduce(
          world.projects,
          Ledger.recover(ledger, now, world.episode_limit),
          &Ledger.enroll(&2, &1)
        )
        |> Map.put("profile", profile)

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
        runs: %{},
        active: %{},
        results: %{},
        result_order: [],
        tick: nil
      }

      case commit(state, initial) do
        {:ok, next} -> {:ok, schedule(next)}
        {:error, _} -> {:stop, :store_write_failed}
      end
    else
      _ -> {:stop, :invalid_or_unavailable_configuration}
    end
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
  def handle_call({:connect, id}, _from, state) do
    gen = nonce()

    case World.connect(state.world, id, gen, state.clock.()) do
      {:ok, world} -> world_reply(state, world, {:ok, gen})
      error -> {:reply, error, state}
    end
  end

  def handle_call({:disconnect, id, gen}, _from, state),
    do: world_transition(state, World.disconnect(state.world, id, gen, state.clock.()))

  def handle_call({:ingest, obs}, _from, state),
    do: world_transition(state, World.ingest(state.world, obs, state.clock.()))

  def handle_call({:ingest_batch, batch}, _from, state)
      when is_list(batch) and length(batch) in 1..32 do
    now = state.clock.()

    result =
      Enum.reduce_while(batch, {:ok, state.world}, fn obs, {:ok, world} ->
        case World.ingest(world, obs, now) do
          {:ok, next} -> {:cont, {:ok, next}}
          error -> {:halt, error}
        end
      end)

    world_transition(state, result)
  end

  def handle_call({:ingest_batch, _}, _from, state), do: {:reply, {:error, :invalid_batch}, state}

  def handle_call(:snapshot, _from, state) do
    projection = World.snapshot(state.world)

    {:reply,
     Map.merge(projection, %{
       profile: state.profile,
       storage_ok?: state.storage_ok?,
       durable?: state.store != Jarvis.Store.Memory,
       revision: state.ledger["revision"],
       pending_jobs:
         map_size(state.runs) + Enum.count(state.active, fn {_, a} -> a.kind == :cognition end),
       enabled_capabilities: state.enabled |> MapSet.to_list() |> Enum.sort(),
       routes:
         state.routes |> Map.values() |> Enum.map(&Route.public/1) |> Enum.sort_by(& &1["id"])
     }), state}
  end

  def handle_call({:command, %Command{kind: :project_status} = cmd}, _from, state) do
    with {:ok, status} <- World.command(state.world, cmd) do
      {:reply, {:ok, Map.put(status, :recall, recall(state, cmd.project_id))}, state}
    else
      error -> {:reply, error, state}
    end
  end

  def handle_call({:command, cmd}, _from, state),
    do: {:reply, World.command(state.world, cmd), state}

  def handle_call({:recall, id}, _from, state) do
    reply = with :ok <- Policy.enrolled(id, state.world.projects), do: {:ok, recall(state, id)}
    {:reply, reply, state}
  end

  def handle_call({:activity_history, project}, _from, state) do
    reply =
      with :ok <- Policy.enrolled(project, state.world.projects) do
        {:ok,
         state.ledger["episodes"]
         |> Enum.filter(&(&1["project_id"] == project))
         |> Enum.sort_by(&{&1["ended_at_ms"], &1["id"]}, :desc)}
      end

    {:reply, reply, state}
  end

  def handle_call({:enroll, id}, _from, state) do
    with :ok <- running(state),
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

  def handle_call({:prepare, id, capability, version, args}, _from, state) do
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

  def handle_call({:prepare_edit, id, workflow_id, expected, recipe}, _from, state) do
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

  def handle_call({:prepare_workflow, id, workflow_id, revision}, _from, state) do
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

  def handle_call({:simulate_workflow, project, recipe}, _from, state) do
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

  def handle_call({:scan, id, project}, _from, state) do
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

  def handle_call({:cognition, %Request{} = req, mode}, _from, state) do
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
               recall(state, req.project_id),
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

  def handle_call({:cognition, _, _}, _from, state),
    do: {:reply, {:error, :invalid_cognitive_request}, state}

  def handle_call({:confirm, id, digest}, _from, state),
    do: respond(confirm(state, id, digest), state)

  def handle_call({:deny, id}, _from, state),
    do: {:reply, :ok, %{state | previews: Map.delete(state.previews, id)}}

  def handle_call({:job, id}, _from, state) do
    job = Ledger.job(state.ledger, id)

    reply =
      if job && MapSet.member?(state.world.projects, job["project_id"]),
        do: {:ok, %{job: job, receipt: state.ledger["receipts"][id], result: state.results[id]}},
        else: {:error, :unknown_job}

    {:reply, reply, state}
  end

  def handle_call({:list, collection, project}, _from, state)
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

  def handle_call(:outbox, _from, state) do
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

  def handle_call({:ack, id, delivery}, _from, state) do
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

  def handle_call({:delete, collection, id}, _from, state)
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

  def handle_call({:clear_history, project}, _from, state) do
    with :ok <- Policy.enrolled(project, state.world.projects) do
      ledger =
        update_in(
          state.ledger,
          ["episodes"],
          &Enum.reject(&1, fn episode -> episode["project_id"] == project end)
        )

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

  def handle_call({:forget_project, project}, _from, state) do
    with :ok <- Policy.enrolled(project, state.world.projects),
         true <- state.world.mode == :paused || {:error, :pause_required},
         true <-
           (map_size(state.runs) == 0 and map_size(state.active) == 0) ||
             {:error, :work_in_progress} do
      ids = for {id, row} <- state.ledger["reminders"], row["project_id"] == project, do: id

      ledger =
        Enum.reduce(~w(checkpoints reminders workflows), state.ledger, fn collection, acc ->
          update_in(acc, [collection], fn rows ->
            Map.reject(rows, fn {_, row} -> row["project_id"] == project end)
          end)
        end)

      ledger =
        ledger
        |> update_in(["outbox"], &Map.drop(&1, ids))
        |> update_in(["projects"], &Map.delete(&1, project))
        |> update_in(["episodes"], &Enum.reject(&1, fn e -> e["project_id"] == project end))
        |> update_in(["jobs"], fn jobs ->
          Map.new(jobs, fn {id, job} ->
            if job["project_id"] == project,
              do:
                {id, Map.take(job, ~w(id digest intent status)) |> Map.put("status", "deleted")},
              else: {id, job}
          end)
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

  def handle_call({:reconcile_scan, id, facts, observed_at}, _from, state) do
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

  def handle_call({:cancel, id}, _from, state) do
    case cancel_job(state, id) do
      {:ok, next} -> {:reply, :ok, schedule(next)}
      {:error, next} -> {:reply, {:error, :store_write_failed}, next}
      :unknown -> {:reply, {:error, :unknown_job}, state}
    end
  end

  def handle_call(:pause, _from, state) do
    world = World.pause(state.world, state.clock.())

    state =
      case update_world(state, world) do
        {:ok, next} -> next
        {:error, next} -> next
      end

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

  def handle_call(:resume, _from, %{storage_ok?: true, world: %{mode: :running}} = state),
    do: {:reply, :ok, state}

  def handle_call(:resume, _from, %{storage_ok?: true} = state) do
    {:reply, :ok,
     schedule(%{state | world: World.resume(state.world), session: nonce(), previews: %{}})}
  end

  def handle_call(:resume, _from, state), do: {:reply, {:error, :store_unavailable}, state}
  def handle_call(:tick, _from, state), do: {:reply, :ok, state |> maintenance() |> schedule()}
  def handle_call(_, _from, state), do: {:reply, {:error, :unknown_request}, state}

  @impl true
  def handle_info({:advance, id}, state), do: {:noreply, advance(state, id)}

  def handle_info({:tick, token}, %{tick: {_, token}} = state),
    do: {:noreply, state |> Map.put(:tick, nil) |> maintenance() |> schedule()}

  def handle_info({:tick, _}, state), do: {:noreply, state}

  def handle_info({ref, result}, state) when is_reference(ref) do
    case Map.pop(state.active, ref) do
      {nil, _} ->
        {:noreply, state}

      {entry, active} ->
        Process.demonitor(ref, [:flush])
        Process.cancel_timer(entry.timer)
        state = %{state | active: active}

        result =
          if state.clock.() >= entry.deadline, do: {:error, :deadline_elapsed}, else: result

        {:noreply, settle_worker(state, entry, result)}
    end
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, state),
    do: {:noreply, fail_worker(state, ref, :worker_failed)}

  def handle_info({:deadline, ref}, state),
    do: {:noreply, fail_worker(state, ref, :deadline_elapsed)}

  def handle_info(_, state), do: {:noreply, state}

  @impl true
  def format_status(status) do
    Map.new(status, fn
      {:log, _} -> {:log, []}
      {key, _} when key in [:state, :message, :reason] -> {key, :redacted}
      pair -> pair
    end)
  end

  @impl true
  def terminate(_, state) do
    Enum.each(state.active, fn {_, entry} -> Process.exit(entry.task.pid, :kill) end)
    state.store.close(state.store_ref)
    :ok
  end

  # Admission and confirmation ------------------------------------------------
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
        with {:ok, recipe} <- Workflow.validate(args["recipe"], project) do
          {:ok,
           %{
             "capability" => capability,
             "version" => version,
             "args" => Map.put(args, "recipe", recipe)
           }}
        end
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

  defp prepare(state, id, plan, body) do
    intent = Contract.digest(body)
    previews = Map.reject(state.previews, fn {_, p} -> p.expires <= state.clock.() end)

    cond do
      not external_id?(id) ->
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
                 Enum.count(state.active, fn {_, a} -> a.kind == :cognition end) < @max_runs ||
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

          case commit(next, ledger) do
            {:ok, next} ->
              next = dispatch(next, id, entry.plan)
              {:ok, %{operation_id: id, status: :accepted}, next}

            {:error, next} ->
              {:error, :store_write_failed, next}
          end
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
             recall(state, plan.project),
             cognitive_catalog(state)
           ),
         true <- digest == plan.context_digest || {:error, :context_changed} do
      :ok
    end
  end

  defp revalidate(state, plan) do
    with :ok <- revision_current(state, plan.recipe_ref),
         :ok <- revision_current(state, plan.edit),
         :ok <- validate_steps(state, plan.steps, plan.project) do
      :ok
    end
  end

  defp revision_current(_, nil), do: :ok

  defp revision_current(state, {id, revision}) do
    if match?(%{"revision" => ^revision}, state.ledger["workflows"][id]),
      do: :ok,
      else: {:error, :workflow_revision_changed}
  end

  defp job_metadata(%{kind: :cognition} = plan),
    do: %{"route" => plan.preview.route, "context_digest" => plan.context_digest}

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
        cond do
          Enum.any?(state.active, fn {_, a} -> a.id == id end) ->
            state

          authorize_project(state, run.project) != :ok or run.session != state.session ->
            finish_run(state, id, "cancelled")

          revision_current(state, run.recipe_ref) != :ok or
              revision_current(state, run.edit) != :ok ->
            finish_run(state, id, "failed")

          run.index >= length(run.steps) ->
            finish_run(state, id, if(run.simulated?, do: "simulated", else: "verified"))

          Enum.at(run.steps, run.index)["capability"] == "project.scan" and
              Enum.any?(state.active, fn {_, a} ->
                a.kind == :scan and a.project == run.project
              end) ->
            finish_run(state, id, "failed")

          true ->
            execute_step(state, id, run, Enum.at(run.steps, run.index))
        end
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
      case capability do
        "project.scan" ->
          ledger =
            ledger
            |> put_in(["jobs", step_id, "status"], "running")
            |> put_in(["jobs", id, "step"], run.index)

          case commit(state, ledger) do
            {:ok, next} ->
              {module, config} = next.executor

              work = fn ->
                case module.scan(run.project, step_id, config) do
                  {:ok, facts} ->
                    if Ledger.valid_scan?(facts),
                      do: {:ok, facts},
                      else: {:error, :invalid_scan_result}

                  _ ->
                    {:error, :scan_failed}
                end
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

        "project.verify" ->
          step_success(state, ledger, id, step_id, run, "simulated")

        "workflow.draft" ->
          case save_recipe(ledger, run, step["args"]["recipe"], step_id, now) do
            {:ok, ledger} -> step_success(state, ledger, id, step_id, run, "verified")
            _ -> step_failure(state, ledger, id, step_id, "failed")
          end

        _ ->
          case Ledger.record(ledger, capability, step["args"], step_id, now) do
            {:ok, ledger} -> step_success(state, ledger, id, step_id, run, "verified")
            _ -> step_failure(state, ledger, id, step_id, "failed")
          end
      end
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
    task =
      Task.Supervisor.async_nolink(state.workers, fn ->
        Process.flag(:sensitive, true)

        try do
          fun.()
        rescue
          _ -> {:error, :worker_failed}
        catch
          _, _ -> {:error, :worker_failed}
        end
      end)

    timer = Process.send_after(self(), {:deadline, task.ref}, timeout)
    entry = Map.merge(entry, %{task: task, timer: timer, deadline: state.clock.() + timeout})
    %{state | active: Map.put(state.active, task.ref, entry)}
  rescue
    _ -> settle_worker(state, entry, {:error, :worker_unavailable})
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
              if result in [{:error, :deadline_elapsed}, {:error, :worker_failed}],
                do: "uncertain",
                else: "failed"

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
    entries = Enum.filter(state.active, fn {_, entry} -> entry.id == id end)

    cond do
      entries != [] ->
        ledger =
          Enum.reduce(entries, state.ledger, fn {_, entry}, acc ->
            stop_worker(entry)

            if entry.kind == :scan,
              do:
                acc
                |> Ledger.mark_scan_stale(entry.project)
                |> Ledger.settle(entry.step_id, "uncertain", state.wall.()),
              else: acc
          end)

        ledger = Ledger.settle(ledger, id, "uncertain", state.wall.())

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

  # Persistence, temporal projections and scheduling -------------------------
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

    Map.put(projection, "focus", %{"state" => focus_state, "sources" => focus})
  end

  defp world_transition(state, {:ok, world}), do: world_reply(state, world, :ok)
  defp world_transition(state, error), do: {:reply, error, state}

  defp world_reply(state, world, reply) do
    case update_world(state, world) do
      {:ok, next} -> {:reply, reply, schedule(next)}
      {:error, next} -> {:reply, {:error, :store_write_failed}, next}
    end
  end

  defp update_world(state, world) do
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
      end)

    ledger =
      update_in(state.ledger, ["episodes"], &Enum.take(episodes ++ &1, world.episode_limit))

    open = if world.episode_limit == 0, do: %{}, else: open_boundaries(state, world)
    ledger = Map.put(ledger, "open_focus", open)
    commit(%{state | world: world}, ledger)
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
          end

        Map.put(acc, id, marker)
      else
        acc
      end
    end)
  end

  defp commit(%{storage_ok?: false} = state, _), do: {:error, state}
  defp commit(%{ledger: current} = state, ledger) when current == ledger, do: {:ok, state}

  defp commit(state, ledger) do
    next = Ledger.bump(ledger)

    case state.store.save(state.store_ref, state.ledger["revision"], next) do
      {:ok, store_ref} -> {:ok, %{state | ledger: next, store_ref: store_ref}}
      _ -> storage_failure(state)
    end
  rescue
    _ -> storage_failure(state)
  end

  defp storage_failure(state) do
    Enum.each(state.active, fn {_, entry} -> stop_worker(entry) end)

    {:error,
     %{
       state
       | storage_ok?: false,
         world: World.pause(state.world, state.clock.()),
         active: %{},
         runs: %{},
         previews: %{},
         results: %{},
         result_order: [],
         session: nonce()
     }}
  end

  defp reply_commit(state, ledger, reply) do
    case commit(state, ledger) do
      {:ok, next} -> {:reply, reply, schedule(next)}
      {:error, next} -> {:reply, {:error, :store_write_failed}, next}
    end
  end

  defp maintenance(state) do
    now = state.clock.()
    state = %{state | previews: Map.reject(state.previews, fn {_, p} -> p.expires <= now end)}

    if running(state) == :ok do
      case update_world(state, World.expire(state.world, now, state.ttl)) do
        {:ok, next} ->
          case commit(next, Ledger.fire_due(next.ledger, next.wall.())) do
            {_, final} -> final
          end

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

      delays =
        [30_000] ++
          if(due, do: [max(0, due - state.wall.())], else: []) ++
          for(
            {_, s} <- state.world.streams,
            s.generation && is_integer(s.last_seen_at_ms),
            do: max(0, s.last_seen_at_ms + state.ttl - now)
          ) ++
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
  defp external_id?(id), do: Contract.id?(id) and not String.starts_with?(id, ["step-", "sim-"])
  defp nonce, do: Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
end
