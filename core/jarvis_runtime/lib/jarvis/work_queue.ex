defmodule Jarvis.WorkQueue do
  @moduledoc "Per-profile durable execution opportunities; domain rows own settlement."
  alias Jarvis.Diagnostics
  alias Jarvis.Journal.{Repo, Context, Interpretation, Memory}
  alias Jarvis.WorkQueue.{Discover, Interpret, Project, Repair}

  def start_link(name, repo) do
    Oban.start_link(
      name: name,
      repo: {Repo, log: false, dynamic_repo: fn -> repo end},
      engine: Oban.Engines.Lite,
      prefix: false,
      shutdown_grace_period: 2_000,
      queues: [discovery: 1, cognition: 1, projection: 1],
      cron: [crontab: [{"* * * * *", Repair}]],
      lifeline: [rescue_after: :timer.minutes(5)],
      pruner: [max_age: 86_400]
    )
  end

  def scope_key(scope), do: Base.encode16(:crypto.hash(:sha256, scope), case: :lower)

  # A committed wanted frontier is authoritative. A lost wake is repaired by
  # discovery; neither a queue failure nor a slow queue may hold an ACK.
  def notify(%{oban: {__MODULE__, gate, cap}}, scope) when is_pid(gate) do
    send(gate, {:journal_wake, cap, scope_key(scope)})
    :ok
  end

  def notify(_, _), do: :ok

  # No raw scope name, record, or model packet becomes a job argument.
  def wake(%{oban: name}, scope), do: insert(name, Discover.new(%{"scope" => scope_key(scope)}))
  def wake(_, _), do: :ok

  defp insert(name, changeset) do
    case Oban.insert(name, changeset) do
      {:ok, _} -> :ok
      _ -> {:error, :queue_unavailable}
    end
  rescue
    _ -> {:error, :queue_unavailable}
  catch
    :exit, _ -> {:error, :queue_unavailable}
  end

  def repair(%Oban.Job{conf: %{name: {__MODULE__, gate, cap} = name}}) do
    case GenServer.call(gate, {:work_scopes, cap}) do
      {:ok, scopes} ->
        if Enum.all?(scopes, &(insert(name, Discover.new(%{"scope" => scope_key(&1)})) == :ok)),
          do: :ok,
          else: {:error, :queue_unavailable}

      _ ->
        :ok
    end
  rescue
    _ -> {:error, :repair_unavailable}
  catch
    :exit, _ -> {:error, :repair_unavailable}
  end

  def perform(
        %Oban.Job{conf: %{name: {__MODULE__, gate, cap} = name}, args: %{"scope" => key}} = job,
        kind
      ) do
    Process.flag(:sensitive, true)

    case GenServer.call(gate, {:work_acquire, cap, kind, key}) do
      {:ok, context} ->
        result = run(kind, name, gate, cap, context, job.args)
        # Only release the physical slot when the provider call returned.
        # An exceptional worker exit remains quarantined by the gate monitor.
        _ = GenServer.call(gate, {:work_release, cap, kind, context.binding})
        result

      {:error, reason} ->
        Diagnostics.emit(:work_attempt, %{
          component: :queue,
          stage: kind,
          unit: job.args["unit"],
          status: :denied,
          reason: reason
        })

        if reason == :busy, do: {:snooze, 2}, else: :ok
    end
  rescue
    error ->
      Diagnostics.exception(:worker_exception, error, __STACKTRACE__, %{
        component: :queue,
        stage: kind
      })

      {:error, :work_unavailable}
  catch
    :exit, _ ->
      Diagnostics.emit(:work_attempt, %{
        component: :queue,
        stage: kind,
        status: :error,
        reason: :exit
      })

      {:error, :work_unavailable}
  end

  defp run(:discover, name, gate, cap, c, _) do
    recover(c, gate, cap)

    with {:ok, %{expiry_pending: false} = scan} <-
           Context.discover(c.journal, c.scope, c.grants, System.system_time(:microsecond)),
         {:ok, units} <- Interpretation.pending_units(c.journal, c.scope),
         true <-
           Enum.all?(units, fn unit ->
             insert(name, Interpret.new(%{"scope" => scope_key(c.scope), "unit" => unit})) == :ok
           end),
         :ok <-
           if(c.memory,
             do: insert(name, Project.new(%{"scope" => scope_key(c.scope)})),
             else: :ok
           ) do
      case scan do
        %{scanned: scanned, wanted: wanted} when scanned < wanted -> {:snooze, 1}
        %{collecting: n} when n > 0 -> {:snooze, 1}
        _ -> :ok
      end
    else
      {:ok, %{expiry_pending: true}} -> {:snooze, 1}
      {:error, :stale_authority} -> :ok
      _ -> {:snooze, 2}
    end
  end

  defp run(:interpret, _name, gate, cap, c, %{"unit" => unit}) when is_integer(unit) do
    case Interpretation.prepare(
           c.journal,
           c.scope,
           c.grants,
           System.system_time(:microsecond),
           unit
         ) do
      {:ok, %{packet: _} = job} ->
        permit = fn -> GenServer.call(gate, {:work_permit, cap, :interpret, c.binding}) == :ok end

        capacity = fn phase ->
          GenServer.call(gate, {:work_provider, cap, :interpret, c.binding, phase})
        end

        persist = fn phase -> Interpretation.provider_phase(c.journal, job, phase) end
        observe = Jarvis.ModelExecution.observer(permit, capacity, persist)

        Diagnostics.with_context(
          %{
            trace: job.attempt,
            worker_id: job.work,
            unit: unit,
            cutoff: job.cutoff,
            purpose: :retained
          },
          fn ->
            Diagnostics.emit(:interpretation_started, %{
              component: :cognition,
              evidence_count: map_size(job.packet.refs),
              count: map_size(job.packet.candidates)
            })

            result =
              plan_interpretation(job, permit, observe)

            settle_interpretation(permit, c, job, result)
          end
        )

      {:ok, :idle} ->
        Diagnostics.emit(:work_attempt, %{
          component: :queue,
          stage: :prepare,
          status: :idle,
          unit: unit
        })

        :ok

      {:error, reason} ->
        Diagnostics.emit(:work_attempt, %{
          component: :queue,
          stage: :prepare,
          unit: unit,
          status: :error,
          reason: reason
        })

        if reason == :stale_authority, do: :ok, else: {:snooze, 2}
    end
  end

  defp run(:project, _name, gate, cap, c, _) do
    case Memory.prepare(c.journal, c.scope, c.grants, c.memory) do
      {:ok, %{action: _} = job} ->
        permit = fn -> GenServer.call(gate, {:work_permit, cap, :project, c.binding}) == :ok end
        result = c.memory.adapter.execute(Map.put(c.memory, :permit, permit), job)

        settle_projection(permit, c, job, result)

      {:ok, _} ->
        :ok

      {:error, :stale_authority} ->
        :ok

      _ ->
        {:snooze, 2}
    end
  end

  defp recover(c, gate, cap) do
    case GenServer.call(gate, {:work_acquire, cap, :recover, scope_key(c.scope)}) do
      {:ok, recovery} ->
        try do
          Interpretation.recover_attempts(
            recovery.journal,
            recovery.scope,
            System.system_time(:microsecond)
          )
        after
          GenServer.call(gate, {:work_release, cap, :recover, recovery.binding})
        end

      _ ->
        :ok
    end
  end

  defp settle(permit, run, remaining) do
    if permit.() do
      case run.() do
        {:error, :busy} when remaining > 0 ->
          Process.sleep(100)
          settle(permit, run, remaining - 1)

        other ->
          other
      end
    else
      {:error, :denied}
    end
  end

  defp plan_interpretation(job, permit, observe) do
    case Jarvis.Core.ContinuousWork.plan(job.packet) do
      {:rule, proposal} ->
        {:deterministic, proposal}

      {:semantic, _} ->
        Jarvis.Cognition.interpret_context(job.route, job.packet, permit, observe)

      error ->
        error
    end
  end

  defp settle_interpretation(permit, c, job, result) do
    case settle(
           permit,
           fn ->
             Interpretation.settle(
               c.journal,
               c.grants,
               job,
               result,
               System.system_time(:microsecond)
             )
           end,
           10
         ) do
      {:ok, :accepted} ->
        :ok

      {:ok, :unavailable} ->
        :interpretation_unavailable

      {:error, reason} ->
        Diagnostics.emit(:interpretation_finished, %{
          component: :journal,
          status: :error,
          reason: reason,
          retained: false
        })

        if reason == :denied, do: :ok, else: {:error, :settlement_unavailable}
    end
  end

  defp settle_projection(permit, c, job, result) do
    case settle(permit, fn -> Memory.settle(c.journal, c.grants, job, result) end, 10) do
      {:ok, disposition} when disposition in [:applied, :retired, :published, :withdrawn] ->
        {:snooze, 1}

      {:error, :denied} ->
        :ok

      _ ->
        {:snooze, 5}
    end
  end
end

defmodule Jarvis.WorkQueue.Discover do
  @moduledoc false
  use Oban.Worker,
    queue: :discovery,
    max_attempts: 10,
    unique: [period: :infinity, states: [:available, :scheduled, :retryable]]

  @impl true
  def perform(job), do: Jarvis.WorkQueue.perform(job, :discover)
end

defmodule Jarvis.WorkQueue.Interpret do
  @moduledoc false
  use Oban.Worker,
    queue: :cognition,
    max_attempts: 10,
    unique: [period: :infinity, states: :incomplete]

  @impl true
  def perform(job) do
    case Jarvis.WorkQueue.perform(job, :interpret) do
      :interpretation_unavailable ->
        # Snoozes preserve Oban's attempt count. Slow repeated deferrals,
        # leaving new observations on their own schedule.
        deferrals = Map.get(job.meta, "snoozed", 0)
        {:snooze, min(60, 5 * Integer.pow(2, min(deferrals, 4)))}

      result ->
        result
    end
  end
end

defmodule Jarvis.WorkQueue.Project do
  @moduledoc false
  use Oban.Worker,
    queue: :projection,
    max_attempts: 10,
    unique: [period: :infinity, states: :incomplete]

  @impl true
  def perform(job), do: Jarvis.WorkQueue.perform(job, :project)
end

defmodule Jarvis.WorkQueue.Repair do
  @moduledoc false
  use Oban.Worker, queue: :discovery, max_attempts: 3, unique: [period: 60, states: :incomplete]
  @impl true
  def perform(job), do: Jarvis.WorkQueue.repair(job)
end
