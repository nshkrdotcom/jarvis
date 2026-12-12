defmodule Jarvis.WorkQueue do
  @moduledoc "Per-profile durable execution opportunities; domain rows own settlement."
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

      {:error, :busy} ->
        {:snooze, 2}

      _ ->
        :ok
    end
  rescue
    _ -> {:error, :work_unavailable}
  catch
    :exit, _ -> {:error, :work_unavailable}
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
        observe = fn phase -> provider(c, gate, cap, job, phase) end
        result = Jarvis.Cognition.interpret_context(job.route, job.packet, permit, observe)

        settle_interpretation(permit, c, job, result)

      {:ok, :idle} ->
        :ok

      {:error, :stale_authority} ->
        :ok

      _ ->
        {:snooze, 2}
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

  defp provider(c, gate, cap, job, :issued) do
    # Reserve the physical lane before the durable issue. If issue or the
    # final permit fails, no provider call takes place and we can release it.
    with :ok <- GenServer.call(gate, {:work_provider, cap, :interpret, c.binding, :issued}) do
      case Interpretation.provider_phase(c.journal, job, :issued) do
        {:ok, :ok} ->
          confirm_issue(gate, cap, c, job)

        _ ->
          GenServer.call(gate, {:work_provider, cap, :interpret, c.binding, :returned})
          {:error, :issue_unavailable}
      end
    end
  end

  defp provider(c, gate, cap, job, phase) when phase in [:returned, :uncertain] do
    # Persist the transport result before releasing physical capacity.
    case Interpretation.provider_phase(c.journal, job, phase) do
      {:ok, :ok} -> GenServer.call(gate, {:work_provider, cap, :interpret, c.binding, phase})
      _ -> {:error, :settlement_unavailable}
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
      {:ok, :accepted} -> :ok
      {:ok, :unavailable} -> {:snooze, 5}
      {:error, :denied} -> :ok
      _ -> {:error, :settlement_unavailable}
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

  defp confirm_issue(gate, cap, c, job) do
    if GenServer.call(gate, {:work_permit, cap, :interpret, c.binding}) == :ok do
      :ok
    else
      provider(c, gate, cap, job, :returned)
      {:error, :denied}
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
  def perform(job), do: Jarvis.WorkQueue.perform(job, :interpret)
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
