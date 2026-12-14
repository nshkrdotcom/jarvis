defmodule Jarvis do
  @moduledoc "Platform-neutral, explicitly hosted cognitive runtime. This trusted in-VM API is not a wire protocol or security sandbox."
  @type server :: GenServer.server()

  def register_host(i, cap, sessions, sources, native),
    do: GenServer.call(i, {:register, cap, sessions, sources, native})

  def native_state(i, frame), do: GenServer.call(i, {:native, frame})
  def gate_health(i), do: GenServer.call(i, :health)

  def interpret_activity_lab(i, binding, run, interval, packet, recipient),
    do: GenServer.call(i, {:experiment_start, binding, run, interval, packet, recipient})

  def delegate_source(i, pid, scope, source, stream),
    do: GenServer.call(i, {:delegate, pid, {scope, source, stream}})

  def open_source(i, token), do: GenServer.call(i, {:open, token})
  def reserve_page(i, lease, spec), do: GenServer.call(i, {:reserve, lease, spec})
  def begin_read(i, ticket), do: GenServer.call(i, {:begin_read, ticket})
  def release_page(i, ticket), do: GenServer.call(i, {:release, ticket})

  def observe_live(i, ticket, first, packet),
    do: GenServer.call(i, {:observe_live, ticket, first, packet})

  def admit(i, ticket, seq, previous, following, items),
    do: GenServer.call(i, {:admit, ticket, seq, previous, following, items})

  def maintenance_enter(i), do: GenServer.call(i, :maintenance_enter)
  def maintenance_leave(i), do: GenServer.call(i, :maintenance_leave)

  def correct_task(i, scope, task, expected, correction),
    do: GenServer.call(i, {:correct_task, scope, task, expected, correction})

  def select_memory(i, scope, task, revision, claim),
    do: GenServer.call(i, {:select_memory, scope, task, revision, claim})

  def resume_task(i, scope, task, cut, until_us),
    do: GenServer.call(i, {:resume_task, scope, task, cut, until_us})

  def answer(i, scope, question), do: GenServer.call(i, {:answer, scope, question})
  def current_work(i, scope), do: GenServer.call(i, {:current_work, scope})
  def timeline(i, scope, request), do: GenServer.call(i, {:timeline, scope, request})
  def current_activity(i), do: GenServer.call(i, :current_activity)
  def editor_history(i, query \\ nil), do: GenServer.call(i, {:editor_history, query})
  def live_view(i, handle), do: GenServer.call(i, {:view, handle})

  def child_spec(%{owner: _} = opts),
    do: %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}, type: :worker}

  def child_spec(opts) do
    %{
      id: Keyword.get(opts, :id, Keyword.get(opts, :name, __MODULE__)),
      start: {__MODULE__, :start_link, [opts]},
      type: :worker
    }
  end

  def start_link(opts \\ [])
  def start_link(%{owner: _} = opts), do: Jarvis.ProfileGate.start_link(opts)
  def start_link(opts) when is_list(opts), do: Jarvis.Runtime.start_link(opts)
  def connect_source(server, source_id), do: call(server, {:connect, source_id})

  def disconnect_source(server, source_id, generation),
    do: call(server, {:disconnect, source_id, generation})

  @doc "Replace trusted checkout scope authority; a changed set invalidates its source generation."
  def configure_checkout(server, projects), do: call(server, {:configure_checkout, projects})

  @doc "Durably admitted committed revision, not a volatile host cursor."
  def checkout_frontier(server, project), do: call(server, {:checkout_frontier, project})

  @doc "Read the durable committed frontier, in-progress page and retained historical gap projection."
  def checkout_position(server, project), do: call(server, {:checkout_position, project})

  @doc "Read an authorized bounded page of original or interpreted work history. Cursor is an observed time and exact record ID."
  def memory_page(server, project, opts \\ []), do: call(server, {:memory_page, project, opts})
  @doc "Read exact original work evidence from the hot or cold store."
  def work_evidence(server, project, id), do: call(server, {:work_evidence, project, id})

  @doc "Submit an evidence-grounded question across currently granted checkouts. No project pin or arbitrary tools."
  def ask_work(server, question, owner \\ "local"), do: call(server, {:ask_work, question, owner})
  def work_answer(server, id, owner \\ "local"), do: call(server, {:work_answer, id, owner})
  @doc "Retain an explicit user correction without overwriting original model output."
  def correct_work(server, project, id, text),
    do: call(server, {:correct_work, project, id, text})

  def work_threads(server, project), do: call(server, {:work_threads, project})

  def ingest(server, observation), do: call(server, {:ingest, observation})
  def ingest_batch(server, batch), do: call(server, {:ingest_batch, batch})
  def snapshot(server), do: call(server, :snapshot)
  def command(server, command), do: call(server, {:command, command})
  def enroll_project(server, id), do: call(server, {:enroll, id})
  def recall(server, project), do: call(server, {:recall, project})

  @doc "Bounded, versioned project world model with evidence-linked state and history."
  def world_model(server, project, opts \\ []), do: call(server, {:world_model, project, opts})

  @doc "Poll a single project's atomic presentation frame. Clear cached content on clear or error."
  def host_frame(server, project, token \\ nil), do: call(server, {:host_frame, project, token})

  @doc "Read bounded material world changes using a runtime-local cursor; compare the returned epoch after reconnect."
  def world_changes(server, cursor \\ 0), do: call(server, {:world_changes, cursor})

  @doc "Inspect selected background route, admitted attention and retention status."
  def world_status(server), do: call(server, :world_status)

  @doc "Prepare metadata for one explicitly selected host image; never capture or dispatch pixels."
  def prepare_visual_selection(server, source, generation, project, descriptor),
    do: call(server, {:prepare_visual_selection, source, generation, project, descriptor})

  @doc "Confirm the exact selection once. The inert receipt grants no inference or capture authority."
  def confirm_visual_selection(server, source, id, digest),
    do: call(server, {:confirm_visual_selection, source, id, digest})

  @doc "Discard an unconfirmed visual selection without affecting other previews."
  def discard_visual_selection(server, source, id),
    do: call(server, {:discard_visual_selection, source, id})

  @doc "Trusted host opt-in to future automatic local interpretation; nil disables and cancels it."
  def configure_background(server, route_id), do: call(server, {:configure_background, route_id})

  @doc "Prepare an exact reviewed scan for the current missing-evidence question."
  def prepare_world_scan(server, project, operation_id \\ :auto),
    do: call(server, {:prepare_world_scan, project, operation_id})

  @doc "Return a reviewed scan candidate for missing or stale evidence; never dispatch it."
  def world_scan_proposal(server, project, operation_id),
    do: call(server, {:world_scan_proposal, project, operation_id})

  @doc "Enroll an opaque host resource. The label is user-visible, not a path or grant."
  def enroll_resource(server, project, id, kind, label, revision),
    do: call(server, {:resource_command, project, {:enroll, id, kind, label, revision}})

  @doc "Report a newer host-validated resource revision; invalidate previous excerpt knowledge."
  def observe_resource(server, project, id, revision),
    do: call(server, {:resource_command, project, {:observe, id, revision}})

  def resources(server, project), do: call(server, {:resources, project})

  @doc "Prepare a read of one enrolled revision; confirmation is required."
  def prepare_resource_read(server, project, id, operation_id \\ :auto),
    do: call(server, {:prepare_resource_read, project, id, operation_id})

  @doc "Prepare a reviewed read selected by the host for an exact open question revision."
  def prepare_question_read(
        server,
        project,
        question_id,
        question_revision,
        resource_id,
        operation_id \\ :auto
      ),
      do:
        call(
          server,
          {:prepare_question_read, project, question_id, question_revision, resource_id,
           operation_id}
        )

  @doc "Save a reviewed-read suggestion for an exact open question and resource revision."
  def plan_question_read(
        server,
        project,
        question_id,
        question_revision,
        resource_id,
        resource_revision
      ),
      do:
        call(
          server,
          {:plan_question_read, project, question_id, question_revision, resource_id,
           resource_revision}
        )

  @doc "Discard an inert read suggestion. Already prepared previews have their own lifecycle."
  def discard_read_plan(server, project, plan_id),
    do: call(server, {:discard_read_plan, project, plan_id})

  @doc "Prepare a saved read suggestion; exact preview confirmation is still required."
  def prepare_planned_read(server, project, plan_id, operation_id \\ :auto),
    do: call(server, {:prepare_planned_read, project, plan_id, operation_id})

  @doc "Replace explicit task prerequisites and optional evidence-linked user progress."
  def revise_task_plan(server, project, task_id, revision, fields),
    do: call(server, {:revise_task_plan, project, task_id, revision, fields})

  @doc "Read a task-specific continuation packet with retained original evidence. Does not select or execute the task."
  def task_resume(server, project, task_id), do: call(server, {:task_resume, project, task_id})

  @doc "Read bounded task-associated questions and reviewed acquisition status, without granting authority."
  def task_questions(server, project, task_id),
    do: call(server, {:task_questions, project, task_id})

  @doc "Return advisory next steps for a task, with retained original evidence."
  def task_steps(server, project, task_id), do: call(server, {:task_steps, project, task_id})

  @doc "Prepare only a current selected-task saved read step. Confirmation is still required."
  def prepare_task_step(server, project, task_id, step_id, operation_id \\ :auto),
    do: call(server, {:prepare_task_step, project, task_id, step_id, operation_id})

  @doc "Prepare a displayed saved-read step only from the current exact host frame; confirmation is still required."
  def prepare_frame_step(server, project, token, task_id, step_id, operation_id \\ :auto),
    do: call(server, {:prepare_frame_step, project, token, task_id, step_id, operation_id})

  @doc "Return task plans and advisory readiness, not inferred completion."
  def task_plans(server, project), do: call(server, {:task_plans, project})

  @doc "Query a bounded retained historical window [from_ms, until_ms), with deterministic task associations."
  def history(server, project, from_ms, until_ms, opts \\ []),
    do: call(server, {:history, project, from_ms, until_ms, opts})

  @doc "Request local synthesis of selected retained history; requires an idle configured background route."
  def request_history_summary(server, project, from_ms, until_ms),
    do: call(server, {:request_history_summary, project, from_ms, until_ms})

  @doc "Configure opt-in periodic history synthesis. Expected revision 0 creates; nil disables."
  def configure_history_schedule(server, project, expected_revision, fields),
    do: call(server, {:configure_history_schedule, project, expected_revision, fields})

  @doc "Inspect durable periodic synthesis settings and last evaluation; nil means not configured."
  def history_schedule(server, project), do: call(server, {:history_schedule, project})

  @doc "Read a retained historical synthesis by its exact context ID, including its original evidence."
  def history_summary(server, project, id), do: call(server, {:history_summary, project, id})

  @doc "List recent retained historical syntheses independently of episode and scan interpretations."
  def history_summaries(server, project, opts \\ []),
    do: call(server, {:history_summaries, project, opts})

  @doc "Clipped coverage of retained closed activity intervals, merging overlapping reports."
  def activity_coverage(server, project, from_ms, until_ms),
    do: call(server, {:activity_coverage, project, from_ms, until_ms})

  @doc "Remove enrolled resource and dependent knowledge while paused."
  def forget_resource(server, project, id),
    do: call(server, {:resource_command, project, {:forget, id}})

  @doc "Return bounded user-established goals, tasks, questions and corrections."
  def intent(server, project), do: call(server, {:intent, project})

  @doc "Create an explicit user goal. These trusted calls never dispatch tools."
  def create_goal(server, project, id, description),
    do: intent_command(server, project, {:create, "goals", id, %{"description" => description}})

  def revise_goal(server, project, id, revision, fields),
    do: intent_command(server, project, {:revise, "goals", id, revision, fields})

  def create_task(server, project, id, description, goal_id \\ nil),
    do:
      intent_command(server, project, {
        :create,
        "tasks",
        id,
        %{"description" => description, "goal_id" => goal_id}
      })

  def revise_task(server, project, id, revision, fields),
    do: intent_command(server, project, {:revise, "tasks", id, revision, fields})

  @doc "Select or clear user-declared task context; close prior activity before changing it."
  def select_task(server, project, task_id),
    do: intent_command(server, project, {:select, task_id})

  def create_question(server, project, id, text, task_id \\ nil),
    do:
      intent_command(server, project, {
        :create,
        "questions",
        id,
        %{"text" => text, "task_id" => task_id}
      })

  def revise_question(server, project, id, revision, fields),
    do: intent_command(server, project, {:revise, "questions", id, revision, fields})

  @doc "Resolve, defer or reopen a tentative model question by optimistic revision."
  def revise_model_question(server, project, id, revision, fields),
    do: call(server, {:revise_model_question, project, id, revision, fields})

  @doc "Supersede an accepted model interpretation with explicit user correction."
  def correct_interpretation(server, project, id, text),
    do: intent_command(server, project, {:correct, id, text})

  def revise_correction(server, project, id, revision, text),
    do: intent_command(server, project, {:revise, "corrections", id, revision, %{"text" => text}})

  @doc "Forget a goal, task or question; reject live selection or dependent records."
  def forget_intent(server, project, collection, id),
    do: intent_command(server, project, {:forget, collection, id})

  defp intent_command(server, project, command),
    do: call(server, {:intent_command, project, command})

  @doc "Return bounded, durable closed activity intervals, newest first."
  def activity_history(server, project), do: call(server, {:activity_history, project})
  @doc "Bounded semantic sessions, newest first. No raw input is retained."
  def review_history(server, project), do: call(server, {:review_history, project})
  def review_card(server, project), do: call(server, {:review_card, project})
  @doc "Admit a manual cutoff or the current consent epoch's eligible automatic close."
  def review(server, project, route, kind, note \\ nil),
    do: call(server, {:review, project, route, kind, note})

  def forget_session(server, project, session_id),
    do: call(server, {:forget_session, project, session_id})

  def prepare_review_checkpoint(server, operation_id, project, revision, text),
    do: call(server, {:review_checkpoint, operation_id, project, revision, text})

  def scan(server, operation_id, project), do: call(server, {:scan, operation_id, project})

  def prepare(server, operation_id, capability, version, args),
    do: call(server, {:prepare, operation_id, capability, version, args})

  def prepare_proposal(server, proposal) do
    with {:ok, {id, capability, version, args}} <- Jarvis.Proposal.operation(proposal),
         do: prepare(server, id, capability, version, args)
  end

  def prepare_edit(server, operation_id, workflow_id, revision, recipe),
    do: call(server, {:prepare_edit, operation_id, workflow_id, revision, recipe})

  def prepare_workflow(server, operation_id, workflow_id, revision),
    do: call(server, {:prepare_workflow, operation_id, workflow_id, revision})

  def simulate_workflow(server, project, recipe),
    do: call(server, {:simulate_workflow, project, recipe})

  def prepare_cognition(server, request), do: call(server, {:cognition, request, :preview})
  def submit_cognition(server, request), do: call(server, {:cognition, request, :submit})
  @doc "Trusted host callback after deliberate consent to the exact displayed preview."
  def confirm(server, operation_id, digest), do: call(server, {:confirm, operation_id, digest})
  def deny(server, operation_id), do: call(server, {:deny, operation_id})
  def job(server, operation_id), do: call(server, {:job, operation_id})
  def list(server, collection, project), do: call(server, {:list, collection, project})
  def outbox(server), do: call(server, :outbox)
  def acknowledge_notification(server, id, delivery), do: call(server, {:ack, id, delivery})
  def delete_record(server, collection, id), do: call(server, {:delete, collection, id})
  def clear_history(server, project), do: call(server, {:clear_history, project})
  def forget_project(server, project), do: call(server, {:forget_project, project})
  @doc "Trusted host evidence for an uncertain read-only scan; never replays the operation."
  def reconcile_scan(server, id, facts, observed_at_ms),
    do: call(server, {:reconcile_scan, id, facts, observed_at_ms})

  def cancel(server, id), do: call(server, {:cancel, id})
  def pause(server), do: call(server, :pause)
  def resume(server), do: call(server, :resume)
  @doc "Run temporal maintenance; useful for deterministic clocks and host wake notifications."
  def tick(server), do: call(server, :tick)

  defp call(server, message), do: GenServer.call(server, message, 5_000)
end
