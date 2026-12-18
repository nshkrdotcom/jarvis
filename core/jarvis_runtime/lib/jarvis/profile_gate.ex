defmodule Jarvis.ProfileGate do
  @moduledoc "Instance authority for retained evidence. Reservations contain no payloads."
  use GenServer

  @impl true
  defdelegate format_status(status), to: Jarvis.Diagnostics, as: :redact_status
  alias Jarvis.{Capacity, Diagnostics, Intake, Journal, WorkQueue}
  alias Jarvis.Core.SourceItem
  alias Jarvis.Journal.{Evidence, Query, Tasks, Memory}

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)
  defp now, do: System.monotonic_time(:millisecond)
  defp local?(p), do: is_pid(p) and node(p) == node() and Process.alive?(p)

  @impl true
  def init(
        %{owner: owner, capability: <<_::256>> = cap, grants: grants, journal: %{} = configured} =
          options
      ) do
    Process.flag(:sensitive, true)
    Process.flag(:trap_exit, true)
    true = local?(owner)

    {:ok, journal} = Journal.boot(configured)
    {:ok, io_tasks} = Task.Supervisor.start_link(max_children: 5)
    queue_cap = make_ref()
    name = {WorkQueue, self(), queue_cap}
    {:ok, queue} = WorkQueue.start_link(name, journal.db)
    journal = Map.put(journal, :oban, name)
    {:ok, capacity} = Capacity.start_link(self(), Journal.execution_uncertainty(journal))

    Process.monitor(owner)

    {:ok,
     %{
       owner: owner,
       cap: cap,
       principals: %{},
       monitors: %{},
       grants: grants,
       phase: :closed,
       binding: nil,
       saved_binding: nil,
       intake: %Intake{},
       offers: %{},
       leases: %{},
       journal: journal,
       arm_baseline: nil,
       journals: Journal.streams(journal),
       deadline_timer: nil,
       persistence_retry: nil,
       writers: %{},
       pending_writers: %{},
       persistence_pending: false,
       io_tasks: io_tasks,
       queue_cap: queue_cap,
       queue: queue,
       readers: %{},
       discoveries: %{},
       db_job: nil,
       capacity: capacity,
       memory: Map.get(options, :memory),
       maintenance: false
     }}
  end

  def init(_), do: {:stop, :journal_required}

  @impl true
  def handle_call(request, {pid, _} = from, s) do
    time = now()

    current = sweep(s, time)

    case dispatch(request, pid, current, time) do
      {:reply, reply, next} ->
        {:reply, reply, transition(s, drive_persistence(next))}

      {:reserve, stream, lease, input, wire, decoded} ->
        case Intake.request(current.intake, stream, lease, from, input, wire, decoded, time) do
          {:ok, intake} ->
            {:noreply, transition(s, drive_persistence(%{current | intake: intake}))}

          {:error, reason} ->
            {:reply, {:error, reason}, transition(s, drive_persistence(current))}
        end

      {:defer, action, run, next} ->
        {:noreply, transition(s, drive_persistence(start_db(next, action, run, from)))}

      {:read, action, run, next} ->
        {:noreply, transition(s, drive_persistence(start_read(next, action, run, from)))}
    end
  end

  defp transition(old, next) do
    next = service_credit(next, now())

    if old.phase != next.phase do
      Diagnostics.emit(:profile_gate, %{
        component: :gate,
        stage: next.phase,
        count: map_size(next.leases)
      })
    end

    if next.phase == :closed and
         (old.persistence_pending != next.persistence_pending or
            old.maintenance != next.maintenance or
            storage_busy?(old) != storage_busy?(next)) do
      :telemetry.execute([:jarvis, :profile_gate, :drain], %{}, %{instance: self()})
      notify_drained(next)
    end

    if old.phase != :closed and next.phase == :closed do
      if pid = old.principals[:controller], do: send(pid, {:jarvis_authority_closed, self()})
    end

    schedule_deadline(next)
  end

  defp schedule_deadline(s) do
    deadlines =
      Enum.map(s.offers, fn {_, offer} -> offer.until end) ++
        Enum.map(s.intake.waiters, & &1.deadline) ++
        for({_id, %{phase: :reserved, deadline: deadline}} <- s.intake.tickets, do: deadline)

    earliest = Enum.min(deadlines, fn -> nil end)

    case {s.deadline_timer, earliest} do
      {{_, ^earliest}, _} ->
        s

      {nil, nil} ->
        s

      {previous, next} ->
        if previous, do: Process.cancel_timer(elem(previous, 0))
        timer = if next, do: {:erlang.start_timer(max(0, next - now()), self(), :deadline), next}
        %{s | deadline_timer: timer}
    end
  end

  defp storage_busy?(s),
    do:
      not is_nil(s.db_job) or map_size(s.readers) > 0 or map_size(s.discoveries) > 0 or
        map_size(s.intake.tickets) > 0 or s.intake.waiters != [] or
        map_size(s.pending_writers) > 0

  defp notify_drained(s) do
    if s.phase == :closed and is_nil(s.saved_binding) and not s.persistence_pending and
         not storage_busy?(s) and not s.maintenance and not active_capacity?(s) do
      if pid = s.principals[:controller], do: send(pid, {:jarvis_authority_drained, self()})
    end
  end

  defp service_credit(%{intake: %{waiters: []}} = s, _), do: s

  defp service_credit(s, t) do
    {intake, replies} = Intake.dispatch(s.intake, s.leases, t)
    Enum.each(replies, fn {from, result} -> reply(from, result) end)
    reconcile(%{s | intake: intake})
  end

  # The gate serializes authority-changing writes only. Database readers and
  # durable workers own independent connections. A task retains intake credit
  # until its monitored DOWN confirms the payload is no longer held.
  defp start_db(%{db_job: nil} = s, action, run, from) do
    case start_io(s, action, run, from) do
      {:ok, job, next} ->
        %{next | db_job: job}

      {:error, next} ->
        reply(from, {:error, :busy})
        if(match?({:arm, _}, action), do: close(next), else: next)
    end
  end

  defp start_read(s, action, run, from) do
    if map_size(s.readers) >= 3 do
      reply(from, {:error, :busy})
      s
    else
      case start_io(s, action, run, from) do
        {:ok, job, next} ->
          put_in(next.readers[job.monitor], job)

        {:error, next} ->
          reply(from, {:error, :busy})
          next
      end
    end
  end

  defp start_io(s, action, run, from) do
    gate = self()
    ref = make_ref()

    case Task.Supervisor.start_child(s.io_tasks, fn ->
           Process.flag(:sensitive, true)

           receive do
             {:run, ^ref, execute} ->
               result =
                 try do
                   execute.()
                 rescue
                   _ -> {:error, :storage}
                 catch
                   _, _ -> {:error, :storage}
                 end

               send(gate, {:journal_result, self(), ref, result})

             {:cancel, ^ref} ->
               :ok
           after
             1_000 -> :ok
           end
         end) do
      {:ok, pid} ->
        monitor = Process.monitor(pid)

        held =
          case action do
            {:admit, id, reader, _, _, _} ->
              Intake.attach_consumer(s.intake, id, reader, pid, now())

            _ ->
              {:ok, s.intake}
          end

        case held do
          {:ok, intake} ->
            send(pid, {:run, ref, run})

            {:ok,
             %{
               ref: ref,
               monitor: monitor,
               pid: pid,
               action: action,
               from: from,
               started: now(),
               result: {:error, :storage}
             }, %{s | intake: intake}}

          _ ->
            send(pid, {:cancel, ref})
            Process.demonitor(monitor, [:flush])
            {:error, s}
        end

      _ ->
        {:error, s}
    end
  end

  defp reply(nil, _), do: :ok
  defp reply(from, result), do: GenServer.reply(from, result)

  defp finish_db(s, %{action: {:arm, key}, from: from}, result) do
    case result do
      {:ok, bytes} when is_map(bytes) and s.phase == :preparing and s.binding == key ->
        reply(from, :confirm_arm)
        %{s | phase: :arming, arm_baseline: bytes}

      _ ->
        reply(from, {:error, :denied})
        close(s)
    end
  end

  defp finish_db(s, %{action: {:open, stream, pid, lease, binding}, from: from}, result) do
    case result do
      {:ok, cursor} ->
        s = %{
          s
          | writers: Map.put(s.writers, stream, cursor.generation),
            pending_writers: Map.delete(s.pending_writers, stream)
        }

        if s.phase == :armed and s.binding == binding and local?(pid) do
          reply(from, {:ok, lease, cursor})
          reconcile(put_in(s.leases[stream], {pid, lease}))
        else
          reply(from, {:error, :denied})

          close(%{
            s
            | writers: Map.delete(s.writers, stream),
              pending_writers: Map.put(s.pending_writers, stream, cursor.generation)
          })
        end

      error ->
        reply(from, error)
        s
    end
  end

  defp finish_db(
         s,
         %{
           action: {:admit, id, pid, stream, lease, deadline},
           from: from,
           pid: consumer
         },
         result
       ) do
    s = %{s | intake: Intake.release(s.intake, id, consumer)}

    if s.phase == :armed and s.leases[stream] == {pid, lease} and local?(pid) and now() < deadline do
      reply(from, result)
    else
      reply(from, {:error, :denied})
    end

    reconcile(s)
  end

  defp finish_db(s, %{action: {:semantic, pid, key, _}, from: from}, result) do
    reply(
      from,
      if(read_key(s) == key and s.principals[:sessions] == pid and local?(pid),
        do: result,
        else: {:error, :denied}
      )
    )

    s
  end

  defp finish_db(s, %{action: {:history, pid, binding}, from: from}, result) do
    reply(
      from,
      if(
        (read_key(s) == binding or (s.phase == :armed and s.binding == binding)) and
          not is_nil(binding) and s.principals[:sessions] == pid and local?(pid),
        do: result,
        else: {:error, :denied}
      )
    )

    s
  end

  defp finish_db(s, %{action: :wake_work}, _), do: s
  defp finish_db(s, %{action: {:wake_work, _}}, _), do: s

  defp finish_db(s, %{action: :disarm}, {:ok, :ok}),
    do: %{s | persistence_pending: false, pending_writers: %{}}

  defp finish_db(s, %{action: {:close_writer, stream}}, {:ok, :ok}),
    do: %{s | pending_writers: Map.delete(s.pending_writers, stream)}

  defp finish_db(s, %{action: {:close_writer, _}}, _error), do: retry_persistence(close(s))
  defp finish_db(s, %{action: :disarm}, _error), do: retry_persistence(close(s))

  defp retry_persistence(%{persistence_retry: nil} = s),
    do: %{s | persistence_retry: :erlang.start_timer(500, self(), :persistence)}

  defp retry_persistence(s), do: s

  defp dispatch(
         {:register, cap, sessions, sources, controller},
         owner,
         %{owner: owner, cap: cap} = s,
         _
       )
       when is_binary(cap) do
    ps = %{sessions: sessions, sources: sources, controller: controller}
    all = [owner | Map.values(ps)]

    if self() not in all and Enum.uniq(all) == all and Enum.all?(all, &local?/1) do
      next = Enum.reduce(Map.values(ps), s, &watch/2)
      {:reply, :ok, %{next | cap: nil, principals: ps}}
    else
      deny(s)
    end
  end

  defp dispatch(
         :maintenance_enter,
         owner,
         %{
           owner: owner,
           phase: :closed,
           db_job: nil,
           persistence_pending: false,
           maintenance: false,
           readers: readers,
           discoveries: discoveries
         } = s,
         _
       )
       when map_size(readers) == 0 and map_size(discoveries) == 0 do
    if storage_busy?(s) or active_capacity?(s),
      do: deny(s),
      else: {:reply, :ok, %{s | maintenance: true, saved_binding: nil}}
  end

  defp dispatch(:maintenance_leave, owner, %{owner: owner, maintenance: true} = s, _),
    do: {:reply, :ok, %{s | maintenance: false}}

  defp dispatch(
         {:controller, {state, _, _}},
         pid,
         %{principals: %{controller: pid}, maintenance: true} = s,
         _
       )
       when state in [:arming, :confirmed], do: deny(s)

  defp dispatch({:controller, :stop}, pid, %{principals: %{controller: pid}} = s, _),
    do: stopped(close(s))

  defp dispatch(
         {:controller, {state, boot, epoch}},
         pid,
         %{principals: %{controller: pid}} = s,
         t
       )
       when is_binary(boot) and byte_size(boot) == 32 and is_integer(epoch) and
              epoch in 1..9_223_372_036_854_775_807 do
    if Regex.match?(~r/\A[0-9a-f]{32}\z/, boot) and boot != String.duplicate("0", 32) do
      collection_transition(state, {boot, epoch}, s, t)
    else
      deny(close(s))
    end
  end

  defp dispatch(
         {:delegate, reader, stream},
         pid,
         %{phase: :armed, principals: %{sources: pid}} = s,
         t
       ) do
    if reader != self() and local?(reader) and Map.has_key?(s.journals, stream) and
         Map.has_key?(s.grants, stream) and
         Map.get(s.grants[stream], :reader, reader) == reader do
      token = make_ref()
      offer = %{pid: reader, token: token, until: t + 15_000}
      {:reply, {:ok, token}, reconcile(put_in(s.offers[stream], offer))}
    else
      deny(s)
    end
  end

  defp dispatch({:open, token}, pid, %{phase: :armed} = s, _) do
    case Enum.find(s.offers, fn {_, o} -> o.token == token and o.pid == pid end) do
      {stream, _} ->
        if Map.has_key?(s.journals, stream), do: open_retained(s, stream, pid), else: deny(s)

      nil ->
        deny(s)
    end
  end

  defp dispatch({:reserve, lease, spec, input}, pid, %{phase: :armed} = s, _) do
    with {stream, _} <- Enum.find(s.leases, fn {_, who} -> who == {pid, lease} end),
         %{capture: ^spec} = grant <- s.grants[stream],
         true <- authorized?(grant, s, stream),
         true <- local?(input),
         %{wire: wire, decoded: decoded} <- spec do
      {:reserve, stream, lease, input, wire, decoded}
    else
      _ -> deny(s)
    end
  end

  defp dispatch({:begin_read, id}, pid, %{phase: :armed} = s, t) do
    case Intake.begin_read(s.intake, id, pid, t) do
      {:ok, intake} -> {:reply, :ok, reconcile(%{s | intake: intake})}
      {:error, reason, intake} -> {:reply, {:error, reason}, reconcile(%{s | intake: intake})}
    end
  end

  defp dispatch({:release, id}, pid, s, _),
    do: {:reply, :ok, reconcile(%{s | intake: Intake.release(s.intake, id, pid)})}

  defp dispatch(
         {:admit, id, seq, previous, following, items},
         pid,
         %{phase: :armed} = s,
         t
       ) do
    with %{
           reader: ^pid,
           lease: lease,
           phase: :reading,
           revoked: false,
           decoded: limit,
           deadline: d
         }
         when d > t <- s.intake.tickets[id],
         {stream, {^pid, ^lease}} <- Enum.find(s.leases, fn {_, v} -> v == {pid, lease} end),
         %{} = p <- s.journals[stream],
         gen when is_integer(gen) <- s.writers[stream],
         true <- authorized_retained?(s.grants[stream], p),
         true <- is_list(items) and length(items) in 1..32,
         true <- length(items) <= Map.get(s.grants[stream].capture, :items, 1),
         true <- :erlang.external_size(items) <= limit do
      recorded = System.system_time(:microsecond)
      run = fn -> Journal.admit(p, gen, seq, previous, following, items, recorded, d) end
      {:read, {:admit, id, pid, stream, lease, d}, run, s}
    else
      _ -> deny(s)
    end
  end

  defp dispatch({:work_scopes, cap}, _pid, %{queue_cap: cap, phase: :armed, journal: p} = s, _)
       when not is_nil(p), do: {:reply, {:ok, Evidence.scopes(p)}, s}

  defp dispatch(
         {:work_acquire, cap, kind, key},
         pid,
         %{queue_cap: cap, phase: :armed, journal: %{} = p} = s,
         _
       ) do
    scope = Enum.find(Evidence.scopes(p), &(WorkQueue.scope_key(&1) == key))

    cond do
      is_nil(scope) ->
        deny(s)

      kind == :discover and map_size(s.discoveries) < 2 ->
        ref = Process.monitor(pid)
        next = put_in(s.discoveries[ref], pid)
        {:reply, {:ok, work_context(s, scope)}, next}

      kind in [:interpret, :recover] ->
        acquire_work(s, :model, kind, pid, scope)

      kind == :project and is_map(s.memory) ->
        acquire_work(s, :projection, kind, pid, scope)

      kind == :project ->
        {:reply, {:error, :disabled}, s}

      true ->
        {:reply, {:error, :busy}, s}
    end
  end

  defp dispatch(
         {:work_permit, cap, kind, binding},
         pid,
         %{queue_cap: cap, phase: :armed, binding: binding} = s,
         _
       ) do
    if work_holder?(s, kind, pid, binding), do: {:reply, :ok, s}, else: deny(s)
  end

  defp dispatch({:work_provider, cap, kind, binding, phase}, pid, %{queue_cap: cap} = s, _)
       when kind == :interpret do
    allowed =
      phase in [:returned, :uncertain] or
        (phase == :issued and s.phase == :armed and s.binding == binding)

    if allowed,
      do: {:reply, Capacity.phase(s.capacity, :model, pid, binding, kind, phase), s},
      else: deny(s)
  end

  defp dispatch({:work_release, cap, kind, binding}, pid, %{queue_cap: cap} = s, _)
       when kind in [:interpret, :recover, :project] do
    {:reply, Capacity.release(s.capacity, lane(kind), pid, binding, kind), s}
  end

  defp dispatch({:work_release, cap, :discover, _}, pid, %{queue_cap: cap} = s, _) do
    case Enum.find(s.discoveries, fn {_, owner} -> owner == pid end) do
      {ref, ^pid} ->
        Process.demonitor(ref, [:flush])
        {:reply, :ok, %{s | discoveries: Map.delete(s.discoveries, ref)}}

      nil ->
        deny(s)
    end
  end

  defp dispatch(
         {:correct_task, scope, task, expected, correction},
         pid,
         %{phase: :armed, principals: %{sessions: pid}, journal: %{} = p} = s,
         _
       ) do
    grants = s.grants

    {:read, {:history, pid, read_key(s)},
     fn ->
       Tasks.correct_task(
         p,
         scope,
         grants,
         task,
         expected,
         correction,
         System.system_time(:microsecond)
       )
     end, s}
  end

  defp dispatch(
         {:select_memory, scope, task, revision, claim},
         pid,
         %{phase: :armed, principals: %{sessions: pid}, journal: %{} = p, memory: %{}} = s,
         _
       ) do
    grants = s.grants

    {:read, {:history, pid, read_key(s)},
     fn ->
       Memory.select(p, scope, grants, task, revision, claim, System.system_time(:microsecond))
     end, s}
  end

  defp dispatch({:semantic_permit, key, nonce}, worker, s, _) do
    if read_key(s) == key and
         Enum.any?(s.readers, fn {_, job} ->
           job.pid == worker and match?({:semantic, _, ^key, ^nonce}, job.action)
         end), do: {:reply, :ok, s}, else: deny(s)
  end

  defp dispatch({:query_capacity, key, nonce, action}, worker, s, _) do
    binding = {key, nonce}

    registered =
      Enum.any?(s.readers, fn {_, job} ->
        job.pid == worker and match?({:semantic, _, ^key, ^nonce}, job.action)
      end)

    if registered or action in [:returned, :uncertain, :release] do
      result =
        semantic_capacity(action, s, key, worker, binding)

      {:reply, result, s}
    else
      deny(s)
    end
  end

  defp dispatch(
         {kind, scope, question, <<_::binary-size(64)>> = actor, <<_::binary-size(32)>> = nonce},
         pid,
         %{principals: %{sessions: pid}, journal: %{}} = s,
         _
       )
       when kind in [:semantic_answer, :synthesize_answer] and is_binary(question) and
              byte_size(question) in 1..1024 do
    case read_key(s) do
      nil ->
        deny(s)

      key ->
        semantic_read(kind, scope, question, actor, nonce, pid, key, s)
    end
  end

  defp dispatch(
         {:answer, scope, question},
         pid,
         %{principals: %{sessions: pid}, journal: %{}} = s,
         _
       ) do
    case read_key(s) do
      nil ->
        deny(s)

      key ->
        {p, grants} = read_context(s)
        {:read, {:history, pid, key}, fn -> Query.answer(p, scope, grants, question) end, s}
    end
  end

  defp dispatch(
         {:resume_task, scope, task, cut, until_us},
         pid,
         %{principals: %{sessions: pid}, journal: %{}} = s,
         _
       ) do
    case read_key(s) do
      nil ->
        deny(s)

      key ->
        {p, grants} = read_context(s)

        {:read, {:history, pid, key},
         fn -> Tasks.resume(p, scope, grants, task, cut, until_us) end, s}
    end
  end

  defp dispatch({:current_work, scope}, pid, %{principals: %{sessions: pid}, journal: %{}} = s, t) do
    case read_key(s) do
      nil ->
        deny(s)

      key ->
        {p, grants} = read_context(s)

        p =
          case s.arm_baseline do
            {started, bytes} -> Map.put(p, :growth, %{elapsed_ms: t - started, bytes: bytes})
            nil -> p
          end

        p = Map.put(p, :memory_enabled, is_map(s.memory))
        {:read, {:history, pid, key}, fn -> Query.current(p, scope, grants) end, s}
    end
  end

  defp dispatch({:collection, scope}, pid, %{principals: %{sessions: pid}, journal: %{}} = s, _) do
    case read_key(s) do
      nil ->
        deny(s)

      key ->
        {p, grants} = read_context(s)
        {:read, {:history, pid, key}, fn -> Query.collection(p, scope, grants) end, s}
    end
  end

  defp dispatch(
         {:timeline, scope, request},
         pid,
         %{principals: %{sessions: pid}, journal: %{}} = s,
         _
       ) do
    case read_key(s) do
      nil ->
        deny(s)

      key ->
        {p, grants} = read_context(s)
        {:read, {:history, pid, key}, fn -> Query.timeline(p, scope, grants, request) end, s}
    end
  end

  defp dispatch(
         {:corpus, scope, request},
         pid,
         %{principals: %{sessions: pid}, journal: %{}} = s,
         _
       ) do
    case read_key(s) do
      nil ->
        deny(s)

      key ->
        {p, grants} = read_context(s)

        {:read, {:history, pid, key},
         fn -> Jarvis.Journal.Corpus.page(p, scope, grants, request) end, s}
    end
  end

  defp dispatch(:health, _, s, _) do
    health = Capacity.status(s.capacity)

    {:reply,
     Map.merge(health, %{
       phase: s.phase,
       persistence_pending: s.persistence_pending,
       storage_busy: storage_busy?(s) or health.model_busy or health.projection_busy,
       journal_boot_id: s.journal.diagnostics.boot_id,
       maintenance: s.maintenance,
       waiting: length(s.intake.waiters),
       usage: Intake.usage(s.intake)
     }), s}
  end

  defp dispatch(_, _, s, _), do: deny(s)
  defp deny(s), do: {:reply, {:error, :denied}, s}

  defp work_context(s, scope),
    do: %{
      journal: s.journal,
      scope: scope,
      grants: s.grants,
      binding: s.binding,
      memory: s.memory
    }

  defp acquire_work(s, lane, kind, pid, scope) do
    case Capacity.acquire(s.capacity, lane, pid, s.binding, kind) do
      :ok -> {:reply, {:ok, work_context(s, scope)}, s}
      error -> {:reply, error, s}
    end
  end

  defp lane(kind) when kind in [:interpret, :recover], do: :model
  defp lane(:project), do: :projection

  defp work_holder?(s, kind, pid, binding) when kind in [:interpret, :recover, :project],
    do: Capacity.holder?(s.capacity, lane(kind), pid, binding, kind)

  defp work_holder?(_, _, _, _), do: false

  defp active_capacity?(s) do
    h = Capacity.status(s.capacity)
    h.model_busy or h.projection_busy
  end

  defp newer_binding?(%{binding: nil}, _), do: true
  defp newer_binding?(%{binding: {boot, old}}, {boot, epoch}), do: epoch > old
  defp newer_binding?(s, _), do: s.phase == :closed

  defp collection_transition(:arming, key, s, _t) do
    newer = newer_binding?(s, key)
    s = close(s)

    cond do
      arm_blocked?(newer, s) or map_size(s.readers) > 0 ->
        deny(s)

      true ->
        p = s.journal

        {:defer, {:arm, key}, fn -> Journal.arm(p) end, %{s | phase: :preparing, binding: key}}
    end
  end

  defp collection_transition(:confirmed, key, %{phase: :arming, binding: key} = s, t) do
    next = %{s | phase: :armed}
    # On an otherwise idle arm, resume durable backlog immediately. This task
    # contains no payload, and maintenance waits for its monitored settlement.
    next = resume_backlog(%{next | arm_baseline: {t, next.arm_baseline}}, next.journal)

    {:reply, :ok, next}
  end

  defp collection_transition(:disarmed, key, s, _t) do
    binding = if newer_binding?(s, key) or s.binding == key, do: key, else: s.binding
    s = %{close(s) | binding: binding}

    if binding == key and not s.persistence_pending and not storage_busy?(s) and not s.maintenance and
         not active_capacity?(s) do
      stopped(%{s | saved_binding: key})
    else
      stopped(s)
    end
  end

  defp collection_transition(_, _, s, _), do: deny(close(s))

  defp authorized_retained?(%{capture: %{representation: rep, locator: locator}, retain: true}, p)
       when locator == p.locator,
       do:
         rep == p.representation and
           SourceItem.allowed?(p, "capture") and SourceItem.allowed?(p, "retain")

  defp authorized_retained?(_, _), do: false

  defp authorized?(grant, s, stream),
    do:
      is_integer(s.writers[stream]) and is_map(s.journals[stream]) and
        authorized_retained?(grant, s.journals[stream])

  defp drop_stream(s, stream) do
    case Map.pop(s.leases, stream) do
      {nil, _} ->
        s

      {{_, lease}, leases} ->
        s =
          case Map.pop(s.writers, stream) do
            {nil, _} ->
              s

            {generation, writers} ->
              %{
                s
                | writers: writers,
                  pending_writers: Map.put(s.pending_writers, stream, generation)
              }
          end

        %{
          s
          | leases: leases,
            intake: Intake.invalidate(s.intake, lease)
        }
    end
  end

  defp drive_persistence(%{persistence_retry: ref} = s) when is_reference(ref), do: s

  defp drive_persistence(%{db_job: nil, persistence_pending: true, journal: p} = s) do
    generations = s.pending_writers

    start_db(s, :disarm, fn -> Journal.disarm(p, generations) end, nil)
    |> ensure_persistence_progress()
  end

  defp drive_persistence(%{db_job: nil, pending_writers: writers} = s)
       when map_size(writers) > 0 do
    {stream, gen} = Enum.at(writers, 0)
    p = s.journals[stream]

    start_db(s, {:close_writer, stream}, fn -> Journal.close_writer(p, gen) end, nil)
    |> ensure_persistence_progress()
  end

  defp drive_persistence(s), do: s

  defp ensure_persistence_progress(%{db_job: nil} = s), do: retry_persistence(s)
  defp ensure_persistence_progress(s), do: s

  defp stopped(%{persistence_pending: true} = s),
    do: {:reply, {:error, :persistence_pending}, s}

  defp stopped(s), do: {:reply, :ok, s}

  defp read_key(%{phase: :armed, binding: binding}), do: {:armed, binding}

  defp read_key(%{
         phase: :closed,
         persistence_pending: false,
         maintenance: false,
         saved_binding: binding
       })
       when not is_nil(binding), do: {:saved, binding}

  defp read_key(_), do: nil

  defp read_context(s) do
    case read_key(s) do
      {:saved, _} ->
        {Map.put(s.journal, :read_mode, :saved),
         Map.filter(s.grants, fn {_, g} -> g[:saved_read] == true end)}

      _ ->
        {s.journal, s.grants}
    end
  end

  defp close(s) do
    persist? =
      s.phase != :closed or s.persistence_pending or map_size(s.pending_writers) > 0

    s = %{
      s
      | phase: :closed,
        arm_baseline: nil,
        saved_binding: nil,
        offers: %{},
        persistence_pending: persist?
    }

    s = Enum.reduce(Map.keys(s.leases), s, &drop_stream(&2, &1))
    reconcile(s)
  end

  defp watch(pid, s) do
    if Map.has_key?(s.monitors, pid), do: s, else: put_in(s.monitors[pid], Process.monitor(pid))
  end

  defp reconcile(s) do
    wanted =
      (Map.values(s.principals) ++
         Enum.map(s.offers, &elem(&1, 1).pid) ++
         Enum.map(s.leases, &elem(elem(&1, 1), 0)) ++
         Enum.flat_map(s.intake.tickets, fn {_, ticket} -> [ticket.reader, ticket.input] end))
      |> Enum.filter(&is_pid/1)

    kept = Map.take(s.monitors, wanted)

    for {pid, ref} <- s.monitors,
        not Map.has_key?(kept, pid),
        do: Process.demonitor(ref, [:flush])

    Enum.reduce(wanted, %{s | monitors: kept}, &watch/2)
  end

  defp sweep(s, t) do
    s =
      sweep_authority(s, t)

    s =
      Enum.reduce(s.leases, s, fn {stream, {pid, _}}, acc ->
        if local?(pid), do: acc, else: drop_stream(acc, stream)
      end)

    expired = fn {_, e} -> e.until <= t end

    reconcile(%{
      s
      | offers: Map.reject(s.offers, expired),
        intake: Intake.expire(s.intake, t)
    })
  end

  @impl true
  def handle_info({:journal_wake, cap, key}, %{queue_cap: cap, phase: :armed, journal: p} = s)
      when not is_nil(p) do
    scope = Enum.find(Evidence.scopes(p), &(WorkQueue.scope_key(&1) == key))
    # Dropping a wake under pressure is safe: the durable cursor is intact.
    if scope && map_size(s.readers) < 3 &&
         not Enum.any?(s.readers, fn {_, j} -> j.action == {:wake_work, key} end) do
      wake_scope(s, key, p, scope)
    else
      {:noreply, s}
    end
  end

  def handle_info({:timeout, ref, :deadline}, %{deadline_timer: {ref, _}} = s) do
    next = %{s | deadline_timer: nil} |> sweep(now()) |> drive_persistence()
    {:noreply, transition(s, next)}
  end

  def handle_info({:timeout, ref, :persistence}, %{persistence_retry: ref} = s) do
    {:noreply, transition(s, drive_persistence(%{s | persistence_retry: nil}))}
  end

  def handle_info({:journal_result, pid, ref, result}, %{db_job: %{pid: pid, ref: ref}} = s),
    do: {:noreply, put_in(s.db_job.result, result)}

  def handle_info({:journal_result, pid, ref, result}, s) do
    case Enum.find(s.readers, fn {_, j} -> j.pid == pid and j.ref == ref end) do
      {monitor, _} -> {:noreply, put_in(s.readers[monitor].result, result)}
      nil -> {:noreply, s}
    end
  end

  def handle_info({:DOWN, ref, :process, pid, _}, %{db_job: %{monitor: ref, pid: pid} = job} = s) do
    next = s |> Map.put(:db_job, nil) |> sweep(now()) |> finish_db(job, job.result)
    {:noreply, transition(s, drive_persistence(next))}
  end

  def handle_info({:capacity_changed, capacity}, %{capacity: capacity} = s) do
    next = transition(s, s |> sweep(now()) |> drive_persistence())
    notify_drained(next)
    {:noreply, next}
  end

  def handle_info({:DOWN, _, :process, owner, _}, %{owner: owner} = s), do: {:stop, :shutdown, s}

  def handle_info({:DOWN, ref, :process, pid, _}, s) do
    cond do
      Map.has_key?(s.readers, ref) ->
        {job, readers} = Map.pop(s.readers, ref)

        {:noreply,
         transition(
           s,
           finish_db(sweep(%{s | readers: readers}, now()), job, job.result)
           |> drive_persistence()
         )}

      s.discoveries[ref] == pid ->
        {:noreply,
         transition(s, drive_persistence(%{s | discoveries: Map.delete(s.discoveries, ref)}))}

      s.monitors[pid] != ref ->
        {:noreply, s}

      pid in Map.values(s.principals) ->
        cap = :crypto.strong_rand_bytes(32)
        send(s.owner, {:register_gate, self(), cap})

        {:noreply,
         transition(
           s,
           drive_persistence(
             close(%{s | cap: cap, principals: %{}, intake: Intake.owner_down(s.intake, pid)})
           )
         )}

      true ->
        offers = Map.reject(s.offers, fn {_, o} -> o.pid == pid end)

        next = %{s | offers: offers, intake: Intake.owner_down(s.intake, pid)}
        {:noreply, transition(s, next |> sweep(now()) |> drive_persistence())}
    end
  end

  def handle_info({:EXIT, pid, _}, s) when pid in [s.queue, s.io_tasks, s.capacity] do
    {:stop, :service_lost, s}
  end

  def handle_info(_, s), do: {:noreply, s}

  @impl true
  def terminate(_, s) do
    # A normal gate exit must not leave linked supervisors running against a
    # closed repository. Local authority has already been revoked.
    Enum.each([s.queue, s.io_tasks, s.capacity], &stop_service/1)
  end

  defp stop_service(nil), do: :ok

  defp stop_service(pid) do
    GenServer.stop(pid, :shutdown, 4_000)
  catch
    :exit, {:noproc, _} -> :ok
    :exit, {:timeout, _} -> Process.exit(pid, :kill)
  end

  defp open_retained(s, stream, pid) do
    if s.db_job || s.persistence_pending do
      {:reply, {:error, :busy}, s}
    else
      lease = make_ref()
      s = drop_stream(s, stream)
      s = %{s | offers: Map.delete(s.offers, stream)}
      p = s.journals[stream]

      handoff_retained(s, stream, p, pid, lease)
    end
  end

  defp semantic_capacity(action, s, key, worker, binding) do
    case action do
      :acquire ->
        if read_key(s) == key,
          do: Capacity.acquire(s.capacity, :model, worker, binding, :answer),
          else: {:error, :denied}

      :issued ->
        if read_key(s) == key,
          do: Capacity.phase(s.capacity, :model, worker, binding, :answer, :issued),
          else: {:error, :denied}

      phase when phase in [:returned, :uncertain] ->
        Capacity.phase(s.capacity, :model, worker, binding, :answer, phase)

      :release ->
        Capacity.release(s.capacity, :model, worker, binding, :answer)

      _ ->
        {:error, :denied}
    end
  end

  defp recall_memory(memory, question, permit, p, scope, grants) do
    if is_map(memory) and String.valid?(question) and permit.(),
      do: Memory.recall(p, scope, grants, memory, question, permit),
      else: Query.answer(p, scope, grants, question, %{memory: :unavailable})
  end

  defp arm_blocked?(newer, s) do
    not newer or s.maintenance or s.persistence_pending or storage_busy?(s) or active_capacity?(s)
  end

  defp resume_backlog(next, p) do
    case start_io(
           next,
           :wake_work,
           fn ->
             Enum.each(Evidence.scopes(p), &WorkQueue.wake(p, &1))
             :ok
           end,
           nil
         ) do
      {:ok, job, n} -> put_in(n.readers[job.monitor], job)
      _ -> next
    end
  end

  defp sweep_authority(s, _t) do
    if s.persistence_pending || !local?(s.owner) ||
         Enum.any?(s.principals, fn {_, p} -> !local?(p) end), do: close(s), else: s
  end

  defp wake_scope(s, key, p, scope) do
    case start_io(s, {:wake_work, key}, fn -> WorkQueue.wake(p, scope) end, nil) do
      {:ok, job, next} -> {:noreply, put_in(next.readers[job.monitor], job)}
      _ -> {:noreply, s}
    end
  end

  defp handoff_retained(s, stream, p, pid, lease) do
    if authorized_retained?(s.grants[stream], p) do
      {:defer, {:open, stream, pid, lease, s.binding}, fn -> Journal.handoff(p) end, s}
    else
      deny(s)
    end
  end

  defp semantic_read(kind, scope, question, actor, nonce, pid, key, s) do
    {p, grants} = read_context(s)
    gate = self()
    memory = s.memory

    permit = fn ->
      GenServer.call(gate, {:semantic_permit, key, nonce}) == :ok and
        GenServer.call(pid, {:read_permit, nonce, actor}) == :ok
    end

    capacity = fn action -> GenServer.call(gate, {:query_capacity, key, nonce, action}) end

    run =
      case kind do
        :synthesize_answer ->
          fn -> Query.synthesize(p, scope, grants, question, permit, capacity) end

        :semantic_answer ->
          fn -> recall_memory(memory, question, permit, p, scope, grants) end
      end

    {:read, {:semantic, pid, key, nonce}, run, s}
  end
end
