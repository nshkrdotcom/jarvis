defmodule Jarvis.Core.Ledger do
  @moduledoc "Pure durable records. JSON-safe data only; no paths, credentials, prompts or source generations."
  alias Jarvis.Contract
  alias Jarvis.Core.WorldModel.{Intent, Knowledge, Resources}
  @max_records 2048
  @max_jobs 4096
  @collections ~w(projects checkpoints reminders workflows jobs receipts outbox)

  def new do
    Map.merge(Map.new(@collections, &{&1, %{}}), %{
      "schema" => 1,
      "revision" => 0,
      "episodes" => [],
      "open_focus" => %{},
      "review_sessions" => %{},
      "profile" => nil,
      "world_knowledge" => %{},
      "scan_history" => []
    })
    |> Intent.normalize()
    |> Resources.normalize()
  end

  # Existing schema-1 profiles migrate additively at the next atomic commit.
  def normalize(data) when is_map(data),
    do:
      data
      |> Map.put_new("review_sessions", %{})
      |> Knowledge.normalize()
      |> Intent.normalize()
      |> Resources.normalize()

  def normalize(data), do: data

  def valid?(data) do
    data = normalize(data)

    Contract.keys?(
      data,
      @collections ++
        ~w(schema revision episodes open_focus profile review_sessions world_knowledge scan_history intent resources)
    ) and
      data["schema"] == 1 and Jarvis.Core.Review.valid?(data["review_sessions"]) and
      Knowledge.valid?(data) and Intent.valid?(data) and Resources.valid?(data) and
      is_integer(data["revision"]) and data["revision"] >= 0 and
      Enum.all?(@collections, fn k ->
        is_map(data[k]) and not is_struct(data[k]) and map_size(data[k]) <= @max_jobs
      end) and
      is_list(data["episodes"]) and length(data["episodes"]) <= 256 and
      is_map(data["open_focus"]) and map_size(data["open_focus"]) <= 32 and
      Enum.all?(data["open_focus"], fn {source, row} ->
        Contract.id?(source) and valid_episode?(row)
      end) and
      (is_nil(data["profile"]) or Contract.id?(data["profile"])) and
      Enum.all?(@collections, fn collection ->
        Enum.all?(data[collection], fn {id, row} ->
          Contract.id?(id) and is_map(row) and not is_struct(row) and
            valid_row?(collection, id, row)
        end)
      end) and Enum.all?(data["episodes"], &valid_episode?/1)
  end

  defp valid_row?("projects", id, row) do
    row["id"] == id and
      (is_nil(row["scan"]) or
         (is_map(row["scan"]) and Contract.utc_ms?(row["scan"]["scanned_at_ms"]) and
            valid_scan?(Map.delete(row["scan"], "scanned_at_ms"))))
  end

  defp valid_row?("checkpoints", id, row),
    do:
      row["id"] == id and Contract.id?(row["project_id"]) and Contract.text?(row["text"], 2048) and
        Contract.utc_ms?(row["created_at_ms"])

  defp valid_row?("reminders", id, row),
    do:
      row["id"] == id and Contract.id?(row["project_id"]) and Contract.text?(row["label"], 256) and
        Contract.text?(row["timezone"], 80) and Contract.utc_ms?(row["due_at_ms"]) and
        row["status"] in ["scheduled", "ready"]

  defp valid_row?("workflows", id, row) do
    row["id"] == id and Contract.id?(row["project_id"]) and is_integer(row["revision"]) and
      row["revision"] in 1..32 and
      is_list(row["revisions"]) and length(row["revisions"]) == row["revision"] and
      Enum.all?(
        row["revisions"],
        &match?({:ok, _}, Jarvis.Core.Workflow.validate(&1, row["project_id"]))
      ) and
      List.last(row["revisions"]) == row["recipe"]
  end

  defp valid_row?("jobs", id, row),
    do:
      row["id"] == id and Contract.id?(row["digest"]) and is_binary(row["status"]) and
        (row["status"] == "deleted" or Contract.id?(row["project_id"]))

  defp valid_row?("receipts", id, row),
    do: row["operation_id"] == id and is_binary(row["status"]) and Contract.utc_ms?(row["at_ms"])

  defp valid_row?("outbox", id, row),
    do:
      row["id"] == id and row["kind"] == "reminder.ready" and row["label"] == "Jarvis reminder" and
        row["delivery"] in ["pending", "delivered_to_host", "displayed"]

  defp valid_episode?(row) when is_map(row),
    do:
      Contract.id?(row["id"]) and Contract.id?(row["project_id"]) and
        Contract.id?(row["source_id"]) and Contract.utc_ms?(row["started_at_ms"]) and
        Contract.utc_ms?(row["ended_at_ms"]) and is_integer(row["duration_ms"]) and
        row["duration_ms"] >= 0 and
        (not Map.has_key?(row, "task_context") or
           Intent.valid_context?(row["task_context"], row["project_id"]))

  defp valid_episode?(_), do: false

  def bump(data), do: Map.update!(data, "revision", &(&1 + 1))

  def enroll(data, id) do
    if Map.has_key?(data["projects"], id) do
      data
    else
      put_in(data, ["projects", id], %{"id" => id, "scan" => nil})
    end
  end

  def job(data, id), do: get_in(data, ["jobs", id])

  def reserve(data, id, digest, type, project, now) do
    count = map_size(data["jobs"])

    case job(data, id) do
      %{"digest" => ^digest} = existing ->
        {:duplicate, existing}

      nil when count < @max_jobs ->
        row = %{
          "id" => id,
          "digest" => digest,
          "type" => type,
          "project_id" => project,
          "status" => "pending",
          "created_at_ms" => now,
          "step" => 0
        }

        {:ok, put_in(data, ["jobs", id], row)}

      nil ->
        {:error, :job_limit}

      _ ->
        {:error, :operation_conflict}
    end
  end

  def settle(data, id, status, now) do
    data
    |> update_in(["jobs", id], &Map.merge(&1, %{"status" => status, "settled_at_ms" => now}))
    |> put_in(["receipts", id], %{"operation_id" => id, "status" => status, "at_ms" => now})
  end

  def recover(data, now, episode_limit \\ 64) do
    data = normalize(data)

    interrupted =
      data["open_focus"] |> Map.values() |> Enum.map(&Map.put(&1, "reason", "incomplete"))

    data =
      data
      |> Map.put("open_focus", %{})
      |> Map.update!("review_sessions", &Jarvis.Core.Review.recover/1)
      |> update_in(["episodes"], fn episodes ->
        Enum.sort_by(interrupted ++ episodes, & &1["ended_at_ms"], :desc)
        |> Enum.take(episode_limit)
      end)

    data =
      update_in(data, ["projects"], fn projects ->
        Map.new(projects, fn {id, row} -> {id, Map.put(row, "scan_stale", true)} end)
      end)

    data =
      Enum.reduce(data["jobs"], data, fn {id, row}, acc ->
        if row["status"] in ["pending", "running"],
          do: settle(acc, id, "uncertain", now),
          else: acc
      end)

    data |> Knowledge.recover(now) |> Knowledge.prune() |> Intent.prune()
  end

  def valid_scan?(facts) do
    Contract.keys?(facts, ~w(branch staged modified untracked conflicted)) and
      (is_nil(facts["branch"]) or Contract.text?(facts["branch"], 256)) and
      Enum.all?(~w(staged modified untracked conflicted), fn k ->
        is_integer(facts[k]) and facts[k] in 0..1_000_000
      end)
  end

  def scan(data, project, facts, now) do
    if valid_scan?(facts) do
      scan = Map.put(facts, "scanned_at_ms", now)
      previous = get_in(data, ["projects", project, "scan"])

      {:ok,
       data
       |> put_in(["projects", project, "scan"], scan)
       |> put_in(["projects", project, "scan_stale"], false)
       |> Knowledge.record_scan(project, scan, previous)
       |> Knowledge.prune()}
    else
      {:error, :invalid_scan_result}
    end
  end

  def mark_scan_stale(data, project) do
    update_in(data, ["projects", project], &Map.put(&1, "scan_stale", true))
  end

  def record(data, "checkpoint.save", args, id, now) do
    add(data, "checkpoints", id, %{
      "id" => id,
      "project_id" => args["project_id"],
      "text" => args["text"],
      "created_at_ms" => now
    })
  end

  def record(data, "reminder.create", args, id, now) do
    if args["due_at_ms"] > now do
      add(
        data,
        "reminders",
        id,
        Map.merge(args, %{"id" => id, "status" => "scheduled", "created_at_ms" => now})
      )
    else
      {:error, :due_time_elapsed}
    end
  end

  def record(_, _, _, _, _), do: {:error, :unsupported_operation}

  def add(data, collection, id, value) do
    cond do
      Map.has_key?(data[collection], id) -> {:error, :duplicate_record}
      map_size(data[collection]) >= @max_records -> {:error, :record_limit}
      true -> {:ok, put_in(data, [collection, id], value)}
    end
  end

  def fire_due(data, now) do
    data["reminders"]
    |> Enum.filter(fn {_, r} -> r["status"] == "scheduled" and r["due_at_ms"] <= now end)
    |> Enum.sort_by(fn {id, r} -> {r["due_at_ms"], id} end)
    |> Enum.reduce(data, fn {id, r}, acc ->
      acc
      |> put_in(["reminders", id], Map.merge(r, %{"status" => "ready", "ready_at_ms" => now}))
      |> put_in(["outbox", id], %{
        "id" => id,
        "kind" => "reminder.ready",
        "label" => "Jarvis reminder",
        "delivery" => "pending"
      })
    end)
  end

  def next_due(data) do
    data["reminders"]
    |> Map.values()
    |> Enum.filter(&(&1["status"] == "scheduled"))
    |> Enum.map(& &1["due_at_ms"])
    |> Enum.min(fn -> nil end)
  end

  def ack(data, id, status, now) when status in ["delivered_to_host", "displayed"] do
    case data["outbox"][id] do
      nil ->
        {:error, :unknown_notification}

      %{"delivery" => "displayed"} ->
        {:ok, data}

      %{"delivery" => ^status} ->
        {:ok, data}

      _ ->
        {:ok,
         data
         |> put_in(["outbox", id, "delivery"], status)
         |> put_in(["outbox", id, "ack_at_ms"], now)}
    end
  end

  def ack(_, _, _, _), do: {:error, :invalid_ack}

  def projection(data, id) do
    facts = data["projects"][id]
    checkpoints = for {_, r} <- data["checkpoints"], r["project_id"] == id, do: r
    reminders = for {_, r} <- data["reminders"], r["project_id"] == id, do: r
    episodes = Enum.filter(data["episodes"], &(&1["project_id"] == id))

    %{
      "project_id" => id,
      "facts" => facts,
      "checkpoint" => Enum.max_by(checkpoints, &{&1["created_at_ms"], &1["id"]}, fn -> nil end),
      "last_episode" => Enum.max_by(episodes, & &1["ended_at_ms"], fn -> nil end),
      "reminders" => Enum.sort_by(reminders, &{&1["due_at_ms"], &1["id"]}) |> Enum.take(16)
    }
  end
end
