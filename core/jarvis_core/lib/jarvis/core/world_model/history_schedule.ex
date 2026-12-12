defmodule Jarvis.Core.WorldModel.HistorySchedule do
  @moduledoc "Opt-in, bounded periodic historical synthesis configuration and durable evaluation cursor."
  alias Jarvis.Contract
  alias Jarvis.Core.WorldModel.History

  @limit 64
  @min_interval 60_000
  @max_interval 86_400_000
  @max_lookback 604_800_000
  @outcomes ~w(admitted already_attempted no_new_evidence insufficient_evidence unavailable)

  def normalize(ledger), do: Map.put_new(ledger, "history_schedules", %{})

  def valid?(ledger) do
    rows = ledger["history_schedules"]

    is_map(ledger["projects"]) and is_map(rows) and not is_struct(rows) and
      map_size(rows) <= @limit and
      valid_schedules?(rows, ledger)
  end

  defp optional_time?(value), do: is_nil(value) or Contract.utc_ms?(value)

  defp valid_period?(fields) do
    interval = fields["interval_ms"]
    lookback = fields["lookback_ms"]

    is_integer(interval) and interval in @min_interval..@max_interval and
      is_integer(lookback) and lookback >= interval and lookback <= @max_lookback
  end

  defp next_due(now, interval) do
    due = now + interval
    if Contract.utc_ms?(due), do: due, else: nil
  end

  def configure(ledger, project, expected, fields, route, now) do
    old = ledger["history_schedules"][project]
    revision = if old, do: old["revision"], else: 0

    cond do
      not Map.has_key?(ledger["projects"], project) ->
        {:error, :unknown_project}

      not is_integer(expected) or expected != revision ->
        {:error, :stale_history_schedule_revision}

      is_nil(fields) ->
        disable(ledger, project, old, revision)

      true ->
        enable(ledger, project, old, revision, fields, route, now)
    end
  end

  defp disable(_, _, nil, _), do: {:error, :unknown_history_schedule}
  defp disable(ledger, _, %{"enabled" => false} = old, _), do: {:ok, ledger, old}

  defp disable(ledger, project, old, revision) do
    if Contract.sequence?(revision + 1) do
      row =
        Map.merge(old, %{
          "revision" => revision + 1,
          "enabled" => false,
          "next_due_at_ms" => nil
        })

      {:ok, put_in(ledger, ["history_schedules", project], row), row}
    else
      {:error, :history_schedule_revision_limit}
    end
  end

  defp enable(ledger, project, old, revision, fields, route, now) do
    cond do
      not Contract.sequence?(revision + 1) ->
        {:error, :history_schedule_revision_limit}

      not valid_fields?(fields) ->
        {:error, :invalid_history_schedule}

      is_nil(route) ->
        {:error, :background_disabled}

      not valid_start?(now, fields) ->
        {:error, :invalid_schedule_time}

      is_nil(old) and map_size(ledger["history_schedules"]) >= @limit ->
        {:error, :history_schedule_limit}

      unchanged_schedule?(old, route, fields) ->
        {:ok, ledger, old}

      true ->
        store_schedule(fields, project, revision, route, now, old, ledger)
    end
  end

  def matches?(%{"enabled" => true, "route_id" => id, "model" => model}, %{
        id: id,
        client: %{model: model}
      }),
      do: true

  def matches?(_, _), do: false

  def clear(ledger, project),
    do: update_in(ledger, ["history_schedules"], &Map.delete(&1, project))

  # Only a retained same-project summary is a valid pointer. A deleted summary
  # must not survive as an opaque identifier in scheduler state.
  def prune(ledger) do
    update_in(ledger, ["history_schedules"], fn rows ->
      prune_schedules(rows, ledger)
    end)
  end

  @doc false
  def evaluate(ledger, row, now) do
    from = max(0, now - row["lookback_ms"])
    watermark = row["evaluated_until_ms"]

    case History.summary_context(ledger, row["project_id"], from, now) do
      {:ok, context} ->
        cond do
          not is_nil(watermark) and
              not Enum.any?(context["evidence"], &(&1["observed_at_ms"] >= watermark)) ->
            {:skip, advance(ledger, row, now, "no_new_evidence", nil)}

          existing = previous_attempt(ledger, context) ->
            {:skip, advance(ledger, row, now, "already_attempted", existing)}

          true ->
            {:admit, context}
        end

      {:error, :insufficient_history_evidence} ->
        {:skip, advance(ledger, row, now, "insufficient_evidence", nil)}

      _ ->
        {:skip, advance(ledger, row, now, "unavailable", nil)}
    end
  end

  defp previous_attempt(ledger, context) do
    ids = evidence_ids(context)

    ledger["world_knowledge"]
    |> Map.values()
    |> Enum.filter(fn row ->
      row["project_id"] == context["project_id"] and
        row["context"]["purpose"] == "summarize_history" and evidence_ids(row["context"]) == ids
    end)
    |> Enum.max_by(&{&1["created_at_ms"], &1["id"]}, fn -> nil end)
    |> case do
      nil -> nil
      row -> row["id"]
    end
  end

  defp evidence_ids(context), do: Enum.map(context["evidence"], & &1["id"]) |> Enum.sort()

  @doc false
  def advance(ledger, row, now, outcome, summary_id) do
    next =
      Map.merge(row, %{
        "next_due_at_ms" => next_due(now, row["interval_ms"]),
        "evaluated_until_ms" => max(now, row["evaluated_until_ms"] || 0),
        "last_outcome" => outcome,
        "last_summary_id" => summary_id || row["last_summary_id"]
      })

    put_in(ledger, ["history_schedules", row["project_id"]], next)
  end

  defp valid_schedule_fields?(project, ledger, row) do
    valid_schedule_identity?(project, ledger, row) and Contract.id?(row["route_id"]) and
      Contract.text?(row["model"], 256) and valid_period?(row) and
      optional_time?(row["next_due_at_ms"]) and optional_time?(row["evaluated_until_ms"])
  end

  defp unchanged_schedule?(old, route, fields) do
    old && old["enabled"] && matches?(old, route) && Map.take(old, Map.keys(fields)) == fields
  end

  defp prune_schedules(rows, ledger) do
    Map.new(rows, fn {project, row} ->
      case ledger["world_knowledge"][row["last_summary_id"]] do
        %{"project_id" => ^project, "context" => %{"purpose" => "summarize_history"}} ->
          {project, row}

        _ ->
          {project, Map.put(row, "last_summary_id", nil)}
      end
    end)
  end

  defp valid_schedules?(rows, ledger) do
    Enum.all?(rows, fn {project, row} ->
      valid_schedule_fields?(project, ledger, row) and
        (row["enabled"] or is_nil(row["next_due_at_ms"])) and
        (is_nil(row["last_summary_id"]) or Contract.id?(row["last_summary_id"])) and
        (is_nil(row["last_outcome"]) or row["last_outcome"] in @outcomes)
    end)
  end

  defp store_schedule(fields, project, revision, route, now, old, ledger) do
    row =
      Map.merge(fields, %{
        "project_id" => project,
        "revision" => revision + 1,
        "enabled" => true,
        "route_id" => route.id,
        "model" => route.client.model,
        "next_due_at_ms" => next_due(now, fields["interval_ms"]),
        "evaluated_until_ms" => if(old, do: old["evaluated_until_ms"], else: nil),
        "last_summary_id" => if(old, do: old["last_summary_id"], else: nil),
        "last_outcome" => if(old, do: old["last_outcome"], else: nil)
      })

    {:ok, put_in(ledger, ["history_schedules", project], row), row}
  end

  defp valid_schedule_identity?(project, ledger, row) do
    Contract.id?(project) and Map.has_key?(ledger["projects"], project) and
      Contract.keys?(
        row,
        ~w(project_id revision enabled route_id model interval_ms lookback_ms next_due_at_ms evaluated_until_ms last_summary_id last_outcome)
      ) and
      row["project_id"] == project and Contract.sequence?(row["revision"]) and
      is_boolean(row["enabled"])
  end

  defp valid_fields?(fields) do
    Contract.keys?(fields, ~w(interval_ms lookback_ms)) and valid_period?(fields)
  end

  defp valid_start?(now, fields) do
    Contract.utc_ms?(now) and not is_nil(next_due(now, fields["interval_ms"]))
  end
end
