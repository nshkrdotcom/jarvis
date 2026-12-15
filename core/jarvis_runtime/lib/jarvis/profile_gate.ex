defmodule Jarvis.ProfileGate do
  @moduledoc "Volatile instance authority. No payloads in reservations or queued view handles."
  use GenServer

  @impl true
  defdelegate format_status(status), to: Jarvis.Diagnostics, as: :redact_status
  alias Jarvis.{Capacity, Diagnostics, Intake, Journal, LivePacket, WorkQueue}
  alias Jarvis.Core.SourceItem
  alias Jarvis.Journal.{Evidence, Query, Tasks, Memory}

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)
  defp now, do: System.monotonic_time(:millisecond)
  defp local?(p), do: is_pid(p) and node(p) == node() and Process.alive?(p)

  @impl true
  def init(%{owner: owner, capability: <<_::256>> = cap, grants: grants} = options) do
    Process.flag(:sensitive, true)
    Process.flag(:trap_exit, true)
    true = local?(owner)

    journal =
      case Map.get(options, :journal) do
        nil ->
          nil

        p ->
          {:ok, active} = Journal.boot(p)
          active
      end

    {:ok, tasks} = Task.Supervisor.start_link(max_children: 2)
    {:ok, io_tasks} = Task.Supervisor.start_link(max_children: 5)
    queue_cap = make_ref()

    {journal, queue} =
      if journal do
        name = {WorkQueue, self(), queue_cap}
        {:ok, queue} = WorkQueue.start_link(name, journal.db)
        {Map.put(journal, :oban, name), queue}
      else
        {nil, nil}
      end

    {:ok, capacity} =
      Capacity.start_link(self(), not is_nil(journal) and Journal.execution_uncertainty(journal))

    Process.monitor(owner)
    Process.send_after(self(), :sweep, 250)

    {:ok,
     %{
       owner: owner,
       cap: cap,
       principals: %{},
       monitors: %{},
       grants: grants,
       phase: :closed,
       binding: nil,
       deadline: nil,
       saved_binding: nil,
       saved_deadline: nil,
       intake: %Intake{},
       offers: %{},
       leases: %{},
       views: %{},
       live_frontiers: %{},
       journal: journal,
       arm_baseline: nil,
       journals: if(journal, do: Journal.streams(journal), else: %{}),
       writers: %{},
       pending_writers: %{},
       persistence_pending: false,
       tasks: tasks,
       io_tasks: io_tasks,
       queue_cap: queue_cap,
       queue: queue,
       readers: %{},
       discoveries: %{},
       db_job: nil,
       capacity: capacity,
       memory: Map.get(options, :memory),
       experiment_route: Map.get(options, :experiment_route),
       experiment: nil,
       maintenance: false
     }}
  end

  @impl true
  def handle_call(request, {pid, _} = from, s) do
    time = now()

    current = sweep(s, time)

    case dispatch(request, pid, current, time) do
      {:reply, reply, next} ->
        {:reply, reply, transition(s, drive_persistence(next))}

      {:reserve, stream, lease, wire, decoded} ->
        case Intake.request(current.intake, stream, lease, from, wire, decoded, time) do
          {:ok, intake} -> {:noreply, transition(s, %{current | intake: intake})}
          {:error, reason} -> {:reply, {:error, reason}, transition(s, current)}
        end

      {:defer, action, run, next} ->
        {:noreply, transition(s, start_db(next, action, run, from))}

      {:read, action, run, next} ->
        {:noreply, transition(s, start_read(next, action, run, from))}
    end
  end

  defp transition(old, next) do
    if old.phase != next.phase do
      Diagnostics.emit(:profile_gate, %{
        component: :gate,
        stage: next.phase,
        count: map_size(next.leases)
      })
    end

    if next.phase == :closed and
         (old.persistence_pending != next.persistence_pending or
            storage_busy?(old) != storage_busy?(next)) do
      :telemetry.execute([:jarvis, :profile_gate, :drain], %{}, %{instance: self()})
    end

    service_credit(next, now())
  end

  defp storage_busy?(s),
    do: not is_nil(s.db_job) or map_size(s.readers) > 0 or map_size(s.discoveries) > 0

  defp service_credit(%{intake: %{waiters: []}} = s, _), do: s

  defp service_credit(s, t) do
    {intake, replies} = Intake.dispatch(s.intake, s.leases, t)
    Enum.each(replies, fn {from, result} -> reply(from, result) end)
    %{s | intake: intake}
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
        %{s | phase: :arming, deadline: now() + 2_000, arm_baseline: bytes}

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

  defp finish_db(s, %{action: {:close_writer, _}}, _error), do: close(s)
  defp finish_db(s, %{action: :disarm}, _error), do: close(s)

  defp dispatch(
         {:register, cap, sessions, sources, native},
         owner,
         %{owner: owner, cap: cap} = s,
         _
       )
       when is_binary(cap) do
    ps = %{sessions: sessions, sources: sources, native: native}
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
    if active_capacity?(s),
      do: deny(s),
      else: {:reply, :ok, %{s | maintenance: true, saved_binding: nil, saved_deadline: nil}}
  end

  defp dispatch(:maintenance_leave, owner, %{owner: owner, maintenance: true} = s, _),
    do: {:reply, :ok, %{s | maintenance: false}}

  defp dispatch(
         {:native, {state, _, _}},
         pid,
         %{principals: %{native: pid}, maintenance: true} = s,
         _
       )
       when state in [:arming, :armed, :confirmed], do: deny(s)

  defp dispatch({:native, :stop}, pid, %{principals: %{native: pid}} = s, _),
    do: stopped(close(s))

  defp dispatch({:native, {state, boot, epoch}}, pid, %{principals: %{native: pid}} = s, t)
       when is_binary(boot) and byte_size(boot) == 32 and is_integer(epoch) and
              epoch in 1..9_223_372_036_854_775_807 do
    if Regex.match?(~r/\A[0-9a-f]{32}\z/, boot) and boot != String.duplicate("0", 32) do
      native_transition(state, {boot, epoch}, s, t)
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
    if reader != self() and local?(reader) and Map.has_key?(s.grants, stream) and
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
        if Map.has_key?(s.journals, stream) do
          open_retained(s, stream, pid)
        else
          lease = make_ref()
          s = drop_stream(s, stream)
          {boot, epoch} = s.binding
          binding = %{boot: boot, epoch: epoch, next_seq: 1}

          next =
            s
            |> put_in([:live_frontiers, stream], %{next_seq: 1, acks: []})
            |> put_in([:leases, stream], {pid, lease})

          {:reply, {:ok, lease, binding},
           reconcile(%{next | offers: Map.delete(next.offers, stream)})}
        end

      nil ->
        deny(s)
    end
  end

  defp dispatch({:reserve, lease, spec}, pid, %{phase: :armed} = s, _) do
    with {stream, _} <- Enum.find(s.leases, fn {_, who} -> who == {pid, lease} end),
         %{capture: ^spec} = grant <- s.grants[stream],
         true <- authorized?(grant, s, stream),
         %{wire: wire, decoded: decoded} <- spec do
      {:reserve, stream, lease, wire, decoded}
    else
      _ -> deny(s)
    end
  end

  defp dispatch({:begin_read, id}, pid, %{phase: :armed} = s, t) do
    case Intake.begin_read(s.intake, id, pid, t) do
      {:ok, intake} -> {:reply, :ok, %{s | intake: intake}}
      {:error, reason, intake} -> {:reply, {:error, reason}, %{s | intake: intake}}
    end
  end

  defp dispatch({:release, id}, pid, s, _),
    do: {:reply, :ok, reconcile(%{s | intake: Intake.release(s.intake, id, pid)})}

  defp dispatch({:observe_live, id, first, packet}, pid, %{phase: :armed} = s, t) do
    with %{
           reader: ^pid,
           lease: lease,
           deadline: d,
           revoked: false,
           phase: :reading,
           decoded: limit
         }
         when d > t <- s.intake.tickets[id],
         {stream, _} <- Enum.find(s.leases, fn {_, v} -> v == {pid, lease} end),
         %{
           owner_display: true,
           capture: %{representation: "activity.events", locator: window} = spec
         } <-
           s.grants[stream],
         true <- authorized?(s.grants[stream], s, stream),
         %{events: events} when is_list(events) and length(events) in 1..128 <-
           packet,
         true <- length(events) <= Map.get(spec, :items, 128),
         true <-
           is_integer(first) and first > 0 and first <= 9_223_372_036_854_775_807 - length(events),
         %{next_seq: _, acks: _} = frontier <- s.live_frontiers[stream],
         true <- :erlang.external_size(packet) <= limit,
         :ok <- LivePacket.validate_input(packet, elem(stream, 0), elem(s.binding, 1), window),
         {:ok, held} <- Intake.attach_consumer(s.intake, id, pid, self(), now()) do
      last = first + length(events) - 1
      digest = :crypto.hash(:sha256, :erlang.term_to_binary(packet, [:deterministic]))
      s = %{s | intake: Intake.release(held, id, self())}

      case live_ack(frontier, first, last, digest) do
        :new -> publish_live(s, stream, frontier, {first, last, digest}, events, t)
        {:ok, receipt} -> {:reply, {:ok, %{receipt | next_seq: frontier.next_seq}}, s}
        {:error, _} = error -> {:reply, error, s}
      end
    else
      _ -> deny(s)
    end
  end

  # Only the registered host session may submit an experiment. The worker
  # owns the private packet; the gate retains only a bounded reservation.
  defp dispatch(
         {:experiment_start, binding, run_id, interval_id, packet, recipient},
         pid,
         %{phase: :armed, binding: binding, principals: %{sessions: pid}} = s,
         t
       ) do
    cond do
      not valid_experiment_input?(recipient, packet) -> deny(s)
      is_nil(s.experiment_route) -> {:reply, {:error, :model_unavailable}, s}
      Capacity.status(s.capacity).model_quarantined -> {:reply, {:error, :model_quarantined}, s}
      experiment_busy?(s) -> {:reply, {:error, :model_busy}, s}
      not (experiment_id?(run_id) and experiment_id?(interval_id)) -> deny(s)
      true -> start_experiment(s, binding, run_id, interval_id, packet, recipient, t)
    end
  end

  defp dispatch(
         {:experiment_invalidate, binding, run},
         pid,
         %{principals: %{sessions: pid}} = s,
         _t
       ) do
    case s.experiment do
      %{binding: ^binding, run: ^run} -> {:reply, :ok, put_in(s.experiment.publishable, false)}
      _ -> {:reply, :ok, s}
    end
  end

  defp dispatch({:experiment_permit, binding, id}, pid, s, t) do
    if experiment_owner?(s, pid, id) and experiment_current?(s, binding, t),
      do: {:reply, :ok, s},
      else: deny(s)
  end

  defp dispatch({:experiment_provider, binding, id, phase}, pid, s, t) do
    if experiment_owner?(s, pid, id) and
         (phase in [:returned, :uncertain] or
            (phase == :issued and experiment_current?(s, binding, t))) do
      {:reply, Capacity.phase(s.capacity, :model, pid, binding, :experiment, phase), s}
    else
      deny(s)
    end
  end

  defp dispatch(
         {:experiment_settle, id, result},
         pid,
         %{experiment: %{id: id, pid: pid, settled: false} = e} = s,
         t
       ) do
    disposition = experiment_disposition(s, e, result, t)
    send(e.recipient, {:activity_lab_result, e.run, id, disposition})

    Diagnostics.emit(:activity_lab, %{
      component: :gate,
      stage: :settled,
      trace: id,
      run: e.run,
      duration_ms: t - e.started,
      status: if(match?({:ok, _}, disposition), do: :accepted, else: :rejected),
      reason: experiment_reason(disposition)
    })

    {:reply, :ok, put_in(s.experiment.settled, true)}
  end

  defp dispatch({:interpret, stream, handle}, pid, %{phase: :armed} = s, t) do
    case s.views[stream] do
      %{handle: ^handle, worker: ^pid, timeout: d} when d > t -> {:reply, :ok, s}
      _ -> deny(s)
    end
  end

  defp dispatch({:live_provider, stream, handle, binding, phase}, pid, s, t) do
    allowed =
      phase in [:returned, :uncertain] or
        (s.phase == :armed and s.binding == binding and
           match?(%{handle: ^handle, worker: ^pid, timeout: d} when d > t, s.views[stream]))

    if allowed,
      do: {:reply, Capacity.phase(s.capacity, :model, pid, binding, :live, phase), s},
      else: deny(s)
  end

  defp dispatch({:settle, stream, handle, value}, pid, %{phase: :armed} = s, t) do
    case s.views[stream] do
      %{handle: ^handle, worker: ^pid, timeout: d} = entry when d > t ->
        entry = %{
          entry
          | value: Map.put(value, :measured, entry.value.measured),
            worker: nil,
            timeout: nil
        }

        :telemetry.execute([:jarvis, :live, :settled], %{}, %{instance: self()})
        {:reply, :ok, put_in(s.views[stream], entry)}

      _ ->
        deny(s)
    end
  end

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

  defp dispatch(
         {:editor_history, query},
         pid,
         %{principals: %{sessions: pid}, journal: %{}} = s,
         _
       ) do
    key = read_key(s)
    {p, grants} = read_context(s)

    sources =
      if key do
        Enum.filter(Journal.streams(p), fn {stream, p} ->
          p.representation == "editor.text" and
            Evidence.stream_allowed?(p, grants[stream], "owner_display")
        end)
      else
        []
      end

    if sources != [] do
      run = fn -> read_histories(sources, query) end

      {:read, {:history, pid, key}, run, s}
    else
      deny(s)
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

  defp dispatch(:current_activity, pid, %{phase: :armed, principals: %{sessions: pid}} = s, _) do
    values =
      s.views
      |> Enum.sort_by(fn {_, v} -> -v.until end)
      |> Enum.take(4)
      |> Enum.map(fn {_, v} -> v.value end)

    {:reply, {:ok, values}, s}
  end

  defp dispatch({:view, handle}, pid, %{phase: :armed, principals: %{sessions: pid}} = s, _) do
    case Enum.find(s.views, fn {_, view} -> view.handle == handle end) do
      {_, view} -> {:reply, {:ok, view.value}, s}
      nil -> deny(s)
    end
  end

  defp dispatch(:health, _, s, _) do
    health = Capacity.status(s.capacity)

    {:reply,
     Map.merge(health, %{
       phase: s.phase,
       persistence_pending: s.persistence_pending,
       storage_busy: storage_busy?(s),
       journal_boot_id: s.journal && s.journal.diagnostics.boot_id,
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

  # Only the bounded RAM-only receipt window lives here. A repeated page does
  # not cancel or restart the current interpretation. No payload enters ACKs.
  defp live_ack(%{next_seq: first}, first, _, _), do: :new

  defp live_ack(%{next_seq: next}, first, _, _) when first > next,
    do: {:error, :cursor_conflict}

  defp live_ack(%{acks: acks, next_seq: next}, first, last, digest) do
    case Enum.find(acks, fn {_, receipt} ->
           first <= receipt.end_seq and last >= receipt.first_seq
         end) do
      {^digest, %{first_seq: ^first, end_seq: ^last} = receipt} -> {:ok, receipt}
      nil when last < next -> {:error, :unavailable_range}
      _ -> {:error, :replay_conflict}
    end
  end

  defp publish_live(s, stream, frontier, {first, last, digest}, events, t) do
    handle = make_ref()
    previous = get_in(s.views, [stream, :history]) || []
    {history, segment, result} = LivePacket.advance(previous, events, t)

    entry = %{
      history: history,
      handle: handle,
      until: elem(hd(history), 0) + 120_000,
      value: result,
      worker: nil,
      timeout: nil,
      wanted: segment
    }

    s = cancel(s, stream)
    {s, entry} = schedule(s, stream, entry, segment, t)

    receipt = %{
      status: :volatile,
      first_seq: first,
      end_seq: last,
      next_seq: last + 1,
      handle: handle
    }

    frontier = %{next_seq: last + 1, acks: Enum.take([{digest, receipt} | frontier.acks], 8)}
    next = s |> put_in([:views, stream], entry) |> put_in([:live_frontiers, stream], frontier)
    {:reply, {:ok, receipt}, next}
  end

  defp newer_binding?(%{binding: nil}, _), do: true
  defp newer_binding?(%{binding: {boot, old}}, {boot, epoch}), do: epoch > old
  defp newer_binding?(s, _), do: s.phase == :closed

  defp native_transition(:arming, key, s, t) do
    newer = newer_binding?(s, key)
    s = close(s)

    cond do
      arm_blocked?(newer, s) or map_size(s.readers) > 0 ->
        deny(s)

      is_nil(s.journal) ->
        {:reply, :confirm_arm, %{s | phase: :arming, binding: key, deadline: t + 2_000}}

      true ->
        p = s.journal

        {:defer, {:arm, key}, fn -> Journal.arm(p) end,
         %{s | phase: :preparing, binding: key, deadline: t + 2_000}}
    end
  end

  defp native_transition(:confirmed, key, %{phase: :arming, binding: key} = s, t) do
    next = %{s | phase: :armed, deadline: t + 2_000}
    # On an otherwise idle arm, resume durable backlog immediately. This task
    # contains no payload, and maintenance waits for its monitored settlement.
    next =
      if next.journal do
        p = next.journal

        resume_backlog(%{next | arm_baseline: {t, next.arm_baseline}}, p)
      else
        next
      end

    {:reply, :ok, next}
  end

  defp native_transition(:armed, key, %{phase: :armed, binding: key} = s, t),
    do: {:reply, :ok, %{s | deadline: t + 2_000}}

  defp native_transition(:disarmed, key, s, t) do
    binding = if newer_binding?(s, key) or s.binding == key, do: key, else: s.binding
    s = %{close(s) | binding: binding}

    if binding == key and not s.persistence_pending and is_nil(s.db_job) and not s.maintenance do
      stopped(%{s | saved_binding: key, saved_deadline: t + 2_000})
    else
      stopped(s)
    end
  end

  defp native_transition(state, key, s, _) when state in [:locked, :stopping] do
    binding = if newer_binding?(s, key), do: key, else: s.binding
    stopped(%{close(s) | binding: binding})
  end

  defp native_transition(_, _, s, _), do: deny(close(s))

  defp schedule(s, _, entry, [], _), do: skip_model(s, entry, :not_applicable)

  defp schedule(s, {scope, _, _} = stream, entry, events, t) do
    case s.grants[stream] do
      %{interpret: %{route: route, destination: dest, model: model}}
      when route.destination == dest and route.client.model == model ->
        gate = self()
        epoch = elem(s.binding, 1)
        journal = s.journal
        handle = entry.handle

        binding = s.binding
        start = make_ref()

        run = fn ->
          receive do
            {:run, ^start} ->
              interpret(gate, stream, handle, route, events, {scope, epoch}, binding, journal)
          after
            1_000 -> :ok
          end
        end

        health = Capacity.status(s.capacity)

        if health.model_busy or health.model_quarantined do
          {s, %{entry | value: Map.put(entry.value, :model, :busy)}}
        else
          start_live_worker(s, run, binding, start, entry, t)
        end

      _ ->
        skip_model(s, entry, :disabled)
    end
  end

  defp start_experiment(s, binding, run_id, id, packet, recipient, t) do
    gate = self()
    route = s.experiment_route
    journal = s.journal
    start = make_ref()

    run = fn ->
      Process.flag(:sensitive, true)

      receive do
        {:run, ^start} ->
          Diagnostics.with_context(%{trace: id, run: run_id, purpose: :activity_lab}, fn ->
            experiment_worker(gate, binding, id, packet, route, journal, recipient, run_id)
          end)
      after
        1_000 -> :ok
      end
    end

    case Task.Supervisor.start_child(s.tasks, run) do
      {:ok, worker} ->
        case Capacity.acquire(s.capacity, :model, worker, binding, :experiment) do
          :ok ->
            monitor = Process.monitor(worker)
            send(worker, {:run, start})

            e = %{
              pid: worker,
              monitor: monitor,
              binding: binding,
              run: run_id,
              id: id,
              recipient: recipient,
              started: t,
              deadline: t + 60_000,
              settled: false,
              publishable: true
            }

            {:reply, :ok, %{s | experiment: e}}

          _ ->
            Process.exit(worker, :shutdown)
            {:reply, {:error, :model_busy}, s}
        end

      _ ->
        {:reply, {:error, :model_busy}, s}
    end
  end

  defp experiment_worker(gate, binding, id, packet, route, journal, recipient, run_id) do
    permit = fn -> GenServer.call(gate, {:experiment_permit, binding, id}) == :ok end
    capacity = fn phase -> GenServer.call(gate, {:experiment_provider, binding, id, phase}) end

    observer =
      Jarvis.ModelExecution.transient(
        journal,
        "desktop",
        Evidence.route_fingerprint(route),
        permit,
        capacity
      )

    observe = fn phase ->
      result = observer.(phase)

      if result == :ok,
        do:
          send(
            recipient,
            {:activity_lab_phase, run_id, id, phase, System.monotonic_time(:millisecond)}
          )

      Diagnostics.emit(:activity_lab, %{
        component: :cognition,
        stage: phase,
        status: if(result == :ok, do: :ok, else: :error)
      })

      result
    end

    result =
      if permit.(),
        do: Jarvis.Cognition.interpret_lab(route, packet, observe),
        else: {:error, :denied}

    Diagnostics.emit(:activity_lab, %{
      component: :cognition,
      stage: :validated,
      status: if(match?({:ok, _}, result), do: :accepted, else: :rejected),
      reason:
        case result do
          {:error, reason} -> reason
          _ -> nil
        end
    })

    GenServer.call(gate, {:experiment_settle, id, result})
  end

  defp skip_model(s, entry, reason) do
    {s, %{entry | wanted: nil, value: Map.put(entry.value, :model, reason)}}
  end

  defp interpret(gate, stream, handle, route, events, {scope, epoch}, binding, journal) do
    Process.flag(:sensitive, true)

    permit = fn -> GenServer.call(gate, {:interpret, stream, handle}) == :ok end

    if permit.() do
      started = now()

      capacity = fn phase ->
        GenServer.call(gate, {:live_provider, stream, handle, binding, phase})
      end

      observe =
        Jarvis.ModelExecution.transient(
          journal,
          scope,
          Evidence.route_fingerprint(route),
          permit,
          capacity
        )

      value = classify(route, events, scope, epoch, observe)
      outcome = GenServer.call(gate, {:settle, stream, handle, value})

      Diagnostics.emit(:inference_finished, %{
        component: :cognition,
        purpose: :activity,
        status: if(outcome == :ok, do: value.model, else: :superseded),
        duration_ms: now() - started,
        count: length(events)
      })
    end
  end

  defp classify(route, events, scope, epoch, observe) do
    case Jarvis.Cognition.classify_activity(route, events, observe) do
      {:ok, relation, refs} ->
        {^scope, _, ^epoch} = context = hd(events).context
        result = LivePacket.validate(relation, refs, context, events)
        status = if relation == result.relation, do: :accepted, else: :unsupported
        Map.put(result, :model, status)

      _ ->
        unresolved(:unavailable)
    end
  end

  defp unresolved(status) do
    %{model: status, relation: :unresolved, completion: :unknown, refs: [], frame_refs: []}
  end

  # Revocation removes publication authority, not the physical model slot.
  defp cancel(s, stream), do: %{s | views: Map.delete(s.views, stream)}

  defp schedule_wanted(%{phase: :armed} = s) do
    Enum.reduce(Enum.sort_by(s.views, fn {_, v} -> -v.until end), s, fn {stream, view}, acc ->
      if is_list(view.wanted) and is_nil(view.worker) and view.until > now() do
        {next, entry} = schedule(acc, stream, view, view.wanted, now())
        put_in(next.views[stream], entry)
      else
        acc
      end
    end)
  end

  defp schedule_wanted(s), do: s

  defp authorized_retained?(%{capture: %{representation: rep, locator: locator}, retain: true}, p)
       when locator == p.locator,
       do:
         rep == p.representation and
           SourceItem.allowed?(p, "capture") and SourceItem.allowed?(p, "retain")

  defp authorized_retained?(_, _), do: false

  defp authorized?(%{capture: %{representation: "activity.events"}, live_apply: true}, s, stream),
    do: not Map.has_key?(s.journals, stream)

  defp authorized?(grant, s, stream),
    do:
      is_integer(s.writers[stream]) and is_map(s.journals[stream]) and
        authorized_retained?(grant, s.journals[stream])

  defp drop_stream(s, stream) do
    case Map.pop(s.leases, stream) do
      {nil, _} ->
        s

      {{_, lease}, leases} ->
        s = cancel(s, stream)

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
            views: Map.delete(s.views, stream),
            live_frontiers: Map.delete(s.live_frontiers, stream),
            intake: Intake.invalidate(s.intake, lease)
        }
    end
  end

  defp drive_persistence(%{db_job: nil, persistence_pending: true, journal: p} = s) do
    generations = s.pending_writers
    start_db(s, :disarm, fn -> Journal.disarm(p, generations) end, nil)
  end

  defp drive_persistence(%{db_job: nil, pending_writers: writers} = s)
       when map_size(writers) > 0 do
    {stream, gen} = Enum.at(writers, 0)
    p = s.journals[stream]
    start_db(s, {:close_writer, stream}, fn -> Journal.close_writer(p, gen) end, nil)
  end

  defp drive_persistence(s), do: s

  defp stopped(%{persistence_pending: true} = s),
    do: {:reply, {:error, :persistence_pending}, s}

  defp stopped(s), do: {:reply, :ok, s}

  defp read_key(%{phase: :armed, binding: binding}), do: {:armed, binding}

  defp read_key(%{
         phase: :closed,
         persistence_pending: false,
         maintenance: false,
         saved_binding: binding,
         saved_deadline: deadline
       })
       when not is_nil(binding) and is_integer(deadline) do
    if now() < deadline, do: {:saved, binding}
  end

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
      not is_nil(s.journal) and
        (s.phase != :closed or s.persistence_pending or map_size(s.pending_writers) > 0)

    s = %{
      s
      | phase: :closed,
        arm_baseline: nil,
        deadline: nil,
        saved_binding: nil,
        saved_deadline: nil,
        offers: %{},
        persistence_pending: persist?,
        experiment: if(s.experiment, do: %{s.experiment | publishable: false}, else: nil)
    }

    s = Enum.reduce(Map.keys(s.leases), s, &drop_stream(&2, &1))
    reconcile(%{s | views: %{}, live_frontiers: %{}})
  end

  defp watch(pid, s) do
    if Map.has_key?(s.monitors, pid), do: s, else: put_in(s.monitors[pid], Process.monitor(pid))
  end

  defp reconcile(s) do
    wanted =
      (Map.values(s.principals) ++
         Enum.map(s.offers, &elem(&1, 1).pid) ++
         Enum.map(s.leases, &elem(elem(&1, 1), 0)) ++
         Enum.map(s.intake.tickets, &elem(&1, 1).reader))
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

    s =
      Enum.reduce(s.views, s, fn {stream, e}, acc ->
        if e.worker && (e.timeout <= t or not local?(e.worker)) do
          put_in(acc.views[stream], %{
            e
            | worker: nil,
              timeout: nil,
              value: Map.put(e.value, :model, :unavailable)
          })
        else
          acc
        end
      end)

    s =
      case s.experiment do
        %{settled: false, deadline: d} = e when d <= t ->
          send(e.recipient, {:activity_lab_result, e.run, e.id, {:error, :timeout}})

          Diagnostics.emit(:activity_lab, %{
            component: :gate,
            stage: :settled,
            trace: e.id,
            run: e.run,
            status: :timeout
          })

          # A killed issued worker is quarantined by Capacity. It must not be
          # concurrently retried while physical execution is uncertain.
          Process.exit(e.pid, :kill)
          put_in(s.experiment.settled, true)

        _ ->
          s
      end

    expired = fn {_, e} -> e.until <= t end

    reconcile(%{
      s
      | offers: Map.reject(s.offers, expired),
        views: Map.reject(s.views, expired),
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

  def handle_info(:sweep, s) do
    Process.send_after(self(), :sweep, 250)
    {:noreply, transition(s, s |> sweep(now()) |> schedule_wanted() |> drive_persistence())}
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
    {:noreply, transition(s, next)}
  end

  def handle_info({:capacity_changed, capacity}, %{capacity: capacity} = s),
    do: {:noreply, transition(s, s |> sweep(now()) |> schedule_wanted() |> drive_persistence())}

  def handle_info({:DOWN, _, :process, owner, _}, %{owner: owner} = s), do: {:stop, :shutdown, s}

  def handle_info(
        {:DOWN, ref, :process, pid, _},
        %{experiment: %{monitor: ref, pid: pid} = e} = s
      ) do
    unless e.settled do
      send(e.recipient, {:activity_lab_result, e.run, e.id, {:error, :interrupted}})

      Diagnostics.emit(:activity_lab, %{
        component: :gate,
        stage: :settled,
        trace: e.id,
        run: e.run,
        status: :interrupted
      })
    end

    {:noreply, transition(s, %{s | experiment: nil})}
  end

  def handle_info({:DOWN, ref, :process, pid, _}, s) do
    cond do
      Map.has_key?(s.readers, ref) ->
        {job, readers} = Map.pop(s.readers, ref)

        {:noreply,
         transition(s, finish_db(sweep(%{s | readers: readers}, now()), job, job.result))}

      s.discoveries[ref] == pid ->
        {:noreply, transition(s, %{s | discoveries: Map.delete(s.discoveries, ref)})}

      s.monitors[pid] != ref ->
        {:noreply, s}

      pid in Map.values(s.principals) ->
        cap = :crypto.strong_rand_bytes(32)
        send(s.owner, {:register_gate, self(), cap})
        {:noreply, transition(s, drive_persistence(close(%{s | cap: cap, principals: %{}})))}

      true ->
        offers = Map.reject(s.offers, fn {_, o} -> o.pid == pid end)

        next = %{s | offers: offers, intake: Intake.owner_down(s.intake, pid)}
        {:noreply, transition(s, next |> sweep(now()) |> drive_persistence())}
    end
  end

  def handle_info({:EXIT, pid, _}, s) when pid in [s.queue, s.tasks, s.io_tasks, s.capacity] do
    {:stop, :service_lost, s}
  end

  def handle_info(_, s), do: {:noreply, s}

  @impl true
  def terminate(_, s) do
    # A normal gate exit must not leave linked supervisors running against a
    # closed repository. Local authority has already been revoked.
    Enum.each([s.queue, s.tasks, s.io_tasks, s.capacity], &stop_service/1)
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

  defp collect_history(query, p, acc) do
    case if(is_nil(query), do: Journal.history(p), else: Journal.search(p, query)) do
      {:ok, rows} -> {:cont, {:ok, acc ++ rows}}
      error -> {:halt, error}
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
    not newer or s.maintenance or s.persistence_pending or not is_nil(s.db_job) or
      active_capacity?(s) or
      map_size(s.discoveries) > 0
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

  defp start_live_worker(s, run, binding, start, entry, t) do
    case Task.Supervisor.start_child(s.tasks, run) do
      {:ok, pid} ->
        case Capacity.acquire(s.capacity, :model, pid, binding, :live) do
          :ok ->
            send(pid, {:run, start})

            {s,
             %{
               entry
               | worker: pid,
                 timeout: t + 20_000,
                 wanted: nil,
                 value: Map.put(entry.value, :model, :pending)
             }}

          _ ->
            Process.exit(pid, :shutdown)
            {s, %{entry | value: Map.put(entry.value, :model, :busy)}}
        end

      _ ->
        {s, %{entry | value: Map.put(entry.value, :model, :busy)}}
    end
  end

  defp sweep_authority(s, t) do
    if s.persistence_pending || (s.deadline && t >= s.deadline) || !local?(s.owner) ||
         Enum.any?(s.principals, fn {_, p} -> !local?(p) end), do: close(s), else: s
  end

  defp wake_scope(s, key, p, scope) do
    case start_io(s, {:wake_work, key}, fn -> WorkQueue.wake(p, scope) end, nil) do
      {:ok, job, next} -> {:noreply, put_in(next.readers[job.monitor], job)}
      _ -> {:noreply, s}
    end
  end

  defp read_histories(sources, query) do
    Enum.reduce_while(sources, {:ok, []}, fn {_, p}, {:ok, acc} ->
      collect_history(query, p, acc)
    end)
    |> case do
      {:ok, rows} ->
        {:ok, rows |> Enum.sort_by(&{&1.occurred_us, &1.recorded_us}, :desc) |> Enum.take(8)}

      error ->
        error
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

  defp valid_experiment_input?(recipient, packet),
    do: local?(recipient) and Jarvis.Core.ActivityLab.valid_packet?(packet)

  defp experiment_busy?(s) do
    health = Capacity.status(s.capacity)
    not is_nil(s.experiment) or health.model_busy or health.experiment_yield
  end

  defp experiment_disposition(s, e, result, t) do
    cond do
      s.phase != :armed or s.binding != e.binding or not e.publishable or not local?(e.recipient) ->
        {:error, :stale}

      t >= e.deadline ->
        {:error, :expired}

      true ->
        result
    end
  end

  defp experiment_reason({:error, reason}), do: reason
  defp experiment_reason(_), do: nil

  defp experiment_id?(id), do: is_binary(id) and byte_size(id) == 32

  defp experiment_owner?(s, pid, id), do: match?(%{pid: ^pid, id: ^id}, s.experiment)

  defp experiment_current?(s, binding, t) do
    s.phase == :armed and s.binding == binding and s.experiment.deadline > t and
      s.experiment.publishable and local?(s.experiment.recipient)
  end
end
