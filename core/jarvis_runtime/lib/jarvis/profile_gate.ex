defmodule Jarvis.ProfileGate do
  @moduledoc "Volatile instance authority. No payloads in reservations or queued view handles."
  use GenServer
  alias Jarvis.{Diagnostics, Intake, Journal, LivePacket}

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)
  defp now, do: System.monotonic_time(:millisecond)
  defp local?(p), do: is_pid(p) and node(p) == node() and Process.alive?(p)

  @impl true
  def init(%{owner: owner, capability: <<_::256>> = cap, grants: grants} = options) do
    Process.flag(:sensitive, true)
    true = local?(owner)

    journal =
      case Map.get(options, :journal) do
        nil ->
          nil

        p ->
          :ok = Journal.configure(p.db)
          {:ok, active} = Journal.boot(p)
          active
      end

    {:ok, tasks} = Task.Supervisor.start_link(max_children: 2)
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
       intake: %Intake{},
       offers: %{},
       leases: %{},
       views: %{},
       journal: journal,
       writer: nil,
       tasks: tasks
     }}
  end

  @impl true
  def handle_call(request, {pid, _}, s) do
    time = now()
    {:reply, reply, next} = dispatch(request, pid, sweep(s, time), time)

    if s.phase != next.phase do
      Diagnostics.emit(:profile_gate, %{
        component: :gate,
        stage: next.phase,
        count: map_size(next.leases)
      })
    end

    {:reply, reply, next}
  end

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

  defp dispatch({:native, :stop}, pid, %{principals: %{native: pid}} = s, _),
    do: {:reply, :ok, close(s)}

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
        lease = make_ref()
        s = drop_stream(s, stream)
        s = %{s | offers: Map.delete(s.offers, stream)}

        case acquire(s, stream) do
          {:ok, frontier, next} ->
            reply = {:ok, lease, frontier || s.binding}
            {:reply, reply, reconcile(put_in(next.leases[stream], {pid, lease}))}

          _ ->
            deny(s)
        end

      nil ->
        deny(s)
    end
  end

  defp dispatch({:reserve, lease, spec}, pid, %{phase: :armed} = s, t) do
    with {stream, _} <- Enum.find(s.leases, fn {_, who} -> who == {pid, lease} end),
         %{capture: ^spec} = grant <- s.grants[stream],
         true <- authorized?(grant, s, stream),
         %{wire: wire, decoded: decoded} <- spec do
      case Intake.reserve(s.intake, lease, pid, wire, decoded, t + 5_000, t) do
        {:ok, id, intake} -> {:reply, {:ok, id}, %{s | intake: intake}}
        {:error, reason, intake} -> {:reply, {:error, reason}, %{s | intake: intake}}
      end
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

  defp dispatch({:apply_live, id, packet}, pid, %{phase: :armed} = s, t) do
    with %{
           reader: ^pid,
           lease: lease,
           deadline: d,
           revoked: false,
           phase: :reading,
           decoded: limit
         }
         when d > t <- s.intake.tickets[id],
         {{scope, _, _} = stream, _} <- Enum.find(s.leases, fn {_, v} -> v == {pid, lease} end),
         %{
           owner_display: true,
           capture: %{representation: "activity.events", locator: window} = spec
         } <-
           s.grants[stream],
         %{events: [%{context: {^scope, ^window, _}} | _] = events} <- packet,
         true <- length(events) <= Map.get(spec, :items, 128),
         true <- :erlang.external_size(packet) <= limit,
         {:ok, result} <- LivePacket.reduce(packet, scope, elem(s.binding, 1)),
         {:ok, held} <- Intake.attach_consumer(s.intake, id, pid, self(), now()) do
      handle = make_ref()

      entry = %{
        handle: handle,
        until: t + 120_000,
        value: Map.put(result, :model, :disabled),
        worker: nil,
        timeout: nil
      }

      s = cancel(s, stream)
      entry = schedule(s, stream, entry, packet.events, t)
      s = %{s | intake: Intake.release(held, id, self())}
      {:reply, {:ok, handle}, put_in(s.views[stream], entry)}
    else
      _ -> deny(s)
    end
  end

  defp dispatch({:interpret, stream, handle}, pid, %{phase: :armed} = s, t) do
    case s.views[stream] do
      %{handle: ^handle, worker: ^pid, timeout: d} when d > t -> {:reply, :ok, s}
      _ -> deny(s)
    end
  end

  defp dispatch({:settle, stream, handle, value}, pid, %{phase: :armed} = s, t) do
    case s.views[stream] do
      %{handle: ^handle, worker: ^pid, timeout: d} = entry when d > t ->
        entry = %{entry | value: value, worker: nil, timeout: nil}
        {:reply, :ok, put_in(s.views[stream], entry)}

      _ ->
        deny(s)
    end
  end

  defp dispatch(
         {:retain, id, seq, previous, following, item},
         pid,
         %{phase: :armed, journal: %{stream: stream} = p, writer: gen} = s,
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
         {^pid, ^lease} <- s.leases[stream],
         true <- authorized?(s.grants[stream], s, stream),
         true <- :erlang.external_size(item) <= limit,
         {:ok, held} <- Intake.attach_consumer(s.intake, id, pid, self(), now()) do
      result =
        Journal.admit(p, gen, seq, previous, following, item, System.system_time(:microsecond))

      Diagnostics.emit(
        :journal_admission,
        Map.merge(
          Diagnostics.outcome(result),
          %{component: :journal, duration_ms: now() - t, retained: match?({:ok, _}, result)}
        )
      )

      next = sweep(%{s | intake: Intake.release(held, id, self())}, now())

      if next.phase == :armed and local?(pid) and now() < d,
        do: {:reply, result, next},
        else: deny(next)
    else
      _ -> deny(s)
    end
  end

  defp dispatch(
         {:editor_history, query},
         pid,
         %{phase: :armed, principals: %{sessions: pid}, journal: %{stream: stream} = p} = s,
         _
       ) do
    if match?(%{owner_display: true, retain: true}, s.grants[stream]) and
         allowed?(p, "owner_display") do
      result = if is_nil(query), do: Journal.history(p), else: Journal.search(p, query)
      next = sweep(s, now())
      if next.phase == :armed, do: {:reply, result, next}, else: deny(next)
    else
      deny(s)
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

  defp dispatch(:health, _, s, _),
    do: {:reply, %{phase: s.phase, usage: Intake.usage(s.intake)}, s}

  defp dispatch(_, _, s, _), do: deny(s)
  defp deny(s), do: {:reply, {:error, :denied}, s}

  defp newer_binding?(%{binding: nil}, _), do: true
  defp newer_binding?(%{binding: {boot, old}}, {boot, epoch}), do: epoch > old
  defp newer_binding?(s, _), do: s.phase == :closed

  defp native_transition(:arming, key, s, t) do
    newer = newer_binding?(s, key)
    s = close(s)

    if newer and set_mode(s, "ready") == :ok do
      {:reply, :confirm_arm, %{s | phase: :arming, binding: key, deadline: t + 2_000}}
    else
      deny(s)
    end
  end

  defp native_transition(:confirmed, key, %{phase: :arming, binding: key} = s, t),
    do: {:reply, :ok, %{s | phase: :armed, deadline: t + 2_000}}

  defp native_transition(:armed, key, %{phase: :armed, binding: key} = s, t),
    do: {:reply, :ok, %{s | deadline: t + 2_000}}

  defp native_transition(state, key, s, _) when state in [:disarmed, :locked, :stopping] do
    binding = if newer_binding?(s, key), do: key, else: s.binding
    {:reply, :ok, %{close(s) | binding: binding}}
  end

  defp native_transition(_, _, s, _), do: deny(close(s))

  defp schedule(s, {scope, _, _} = stream, entry, events, t) do
    case s.grants[stream] do
      %{interpret: %{route: route, destination: dest, model: model}}
      when route.destination == dest and route.client.model == model ->
        gate = self()
        epoch = elem(s.binding, 1)
        handle = entry.handle

        run = fn -> interpret(gate, stream, handle, route, events, {scope, epoch}) end

        case Task.Supervisor.start_child(s.tasks, run) do
          {:ok, pid} -> %{entry | worker: pid, timeout: t + 20_000, value: unresolved(:pending)}
          _ -> %{entry | value: unresolved(:busy)}
        end

      _ ->
        entry
    end
  end

  defp interpret(gate, stream, handle, route, events, {scope, epoch}) do
    Process.flag(:sensitive, true)

    with :ok <- GenServer.call(gate, {:interpret, stream, handle}) do
      started = now()

      value = classify(route, events, scope, epoch)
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

  defp classify(route, events, scope, epoch) do
    case Jarvis.Cognition.classify_activity(route, events) do
      {:ok, relation, refs} ->
        packet = %{relation: relation, refs: refs, events: events}
        {:ok, result} = LivePacket.reduce(packet, scope, epoch)
        status = if relation == result.relation, do: :accepted, else: :unsupported
        Map.put(result, :model, status)

      _ ->
        unresolved(:unavailable)
    end
  end

  defp unresolved(status) do
    %{model: status, relation: :unresolved, completion: :unknown, refs: [], frame_refs: []}
  end

  defp cancel(s, stream) do
    case s.views[stream] do
      %{worker: pid} when is_pid(pid) -> Process.exit(pid, :kill)
      _ -> :ok
    end

    %{s | views: Map.delete(s.views, stream)}
  end

  defp allowed?(p, purpose) do
    case JSON.decode(p.rules) do
      {:ok, rules} when is_list(rules) ->
        rule = %{"purpose" => purpose, "locator" => p.locator, "representation" => "editor.text"}

        Enum.all?(rules, fn r ->
          is_map(r) and map_size(r) == 3 and r["locator"] == p.locator and
            r["representation"] == "editor.text" and
            r["purpose"] in ~w(capture retain owner_display index)
        end) and rule in rules

      _ ->
        false
    end
  end

  defp authorized?(
         %{capture: %{representation: "editor.text", locator: locator}, retain: true},
         %{journal: %{stream: key, locator: locator} = p, writer: gen},
         key
       )
       when is_integer(gen), do: allowed?(p, "capture") and allowed?(p, "retain")

  defp authorized?(%{capture: %{representation: "activity.events"}, live_apply: true}, _, _),
    do: true

  defp authorized?(_, _, _), do: false

  defp acquire(%{journal: %{stream: stream} = p} = s, stream) do
    with true <- allowed?(p, "capture") and allowed?(p, "retain"),
         {:ok, cursor} <- Journal.handoff(p) do
      {:ok, cursor, %{s | writer: cursor.generation}}
    end
  end

  defp acquire(s, _), do: {:ok, nil, s}

  defp set_mode(%{journal: nil}, _), do: :ok

  defp set_mode(s, mode) do
    case Journal.mode(s.journal, mode) do
      {:ok, :ok} -> :ok
      error -> error
    end
  end

  defp drop_stream(s, stream) do
    case Map.pop(s.leases, stream) do
      {nil, _} ->
        s

      {{_, lease}, leases} ->
        s = cancel(s, stream)

        s =
          if s.writer && s.journal.stream == stream do
            {:ok, :ok} = Journal.close_writer(s.journal, s.writer)
            %{s | writer: nil}
          else
            s
          end

        %{
          s
          | leases: leases,
            views: Map.delete(s.views, stream),
            intake: Intake.invalidate(s.intake, lease)
        }
    end
  end

  defp close(s) do
    if s.phase != :closed do
      :ok = set_mode(s, "disarmed")
    end

    s = Enum.reduce(Map.keys(s.leases), s, &drop_stream(&2, &1))
    reconcile(%{s | phase: :closed, deadline: nil, offers: %{}, views: %{}})
  end

  defp watch(pid, s) do
    if Map.has_key?(s.monitors, pid), do: s, else: put_in(s.monitors[pid], Process.monitor(pid))
  end

  defp reconcile(s) do
    wanted =
      Map.values(s.principals) ++
        Enum.map(s.offers, &elem(&1, 1).pid) ++
        Enum.map(s.leases, &elem(elem(&1, 1), 0)) ++
        Enum.map(s.intake.tickets, &elem(&1, 1).reader)

    kept = Map.take(s.monitors, wanted)

    for {pid, ref} <- s.monitors,
        not Map.has_key?(kept, pid),
        do: Process.demonitor(ref, [:flush])

    Enum.reduce(wanted, %{s | monitors: kept}, &watch/2)
  end

  defp sweep(s, t) do
    s =
      if (s.deadline && t >= s.deadline) || !local?(s.owner) ||
           Enum.any?(s.principals, fn {_, p} -> !local?(p) end), do: close(s), else: s

    s =
      Enum.reduce(s.leases, s, fn {stream, {pid, _}}, acc ->
        if local?(pid), do: acc, else: drop_stream(acc, stream)
      end)

    s =
      Enum.reduce(s.views, s, fn {stream, e}, acc ->
        if e.worker && (e.timeout <= t or not local?(e.worker)) do
          Process.exit(e.worker, :kill)

          put_in(acc.views[stream], %{
            e
            | worker: nil,
              timeout: nil,
              value: unresolved(:unavailable)
          })
        else
          acc
        end
      end)

    expired = fn {_, e} -> e.until <= t end

    reconcile(%{
      s
      | offers: Map.reject(s.offers, expired),
        views: Map.reject(s.views, expired),
        intake: Intake.expire(s.intake, t)
    })
  end

  @impl true
  def handle_info(:sweep, s) do
    Process.send_after(self(), :sweep, 250)
    {:noreply, sweep(s, now())}
  end

  def handle_info({:DOWN, _, :process, owner, _}, %{owner: owner} = s), do: {:stop, :shutdown, s}

  def handle_info({:DOWN, ref, :process, pid, _}, s) do
    cond do
      s.monitors[pid] != ref ->
        {:noreply, s}

      pid in Map.values(s.principals) ->
        cap = :crypto.strong_rand_bytes(32)
        send(s.owner, {:register_gate, self(), cap})
        {:noreply, close(%{s | cap: cap, principals: %{}})}

      true ->
        offers = Map.reject(s.offers, fn {_, o} -> o.pid == pid end)
        {:noreply, sweep(%{s | offers: offers, intake: Intake.owner_down(s.intake, pid)}, now())}
    end
  end

  def handle_info(_, s), do: {:noreply, s}
end
