defmodule Jarvis.Core.Review do
  @moduledoc "Portable, bounded session reduction and deterministic handoff evidence."
  alias Jarvis.Contract

  @idle_ms 180_000
  @minimum_ms 300_000
  @limit 128
  @fields ~w(id source_id project_id started_at_ms ended_at_ms active_ms idle_at_ms phase reason revision)

  def valid?(rows) when is_map(rows) and map_size(rows) <= @limit do
    Enum.all?(rows, fn {id, row} ->
      valid_review_fields?(row, id) and
        (is_nil(row["idle_at_ms"]) or Contract.utc_ms?(row["idle_at_ms"])) and
        row["phase"] in ~w(active idle closed) and
        row["reason"] in [nil, "idle", "gap", "scope_changed", "incomplete"] and
        Contract.sequence?(row["revision"])
    end)
  end

  def valid?(_), do: false

  def recover(rows) do
    Map.new(rows, fn {id, row} ->
      {id, if(row["phase"] == "closed", do: row, else: close(row, "incomplete"))}
    end)
  end

  @doc "Reduce only committed canonical samples. UTC boundaries are anchored to a monotonic clock."
  def advance(rows, before, after_world, epoch, anchor_mono, anchor_wall) do
    {rows, closed, broken} =
      Enum.reduce(after_world.streams, {rows, [], []}, fn {source, current},
                                                          {acc, closed, broken} ->
        previous = before.streams[source]

        open =
          open_review(acc, source)

        gap? =
          gap?(previous, current)

        changed? =
          changed_project?(previous, current, open)

        sample? =
          new_sample?(previous, current)

        broken? = (previous.generation != nil and gap?) or changed?
        broken = if broken?, do: [source | broken], else: broken

        {acc, open} =
          close_interrupted(acc, open, gap?, changed?)

        if sample? and current.session in [:active, :idle] do
          at = max(0, anchor_wall + current.last_seen_at_ms - anchor_mono)

          active? =
            current.session == :active and current.engaged == true and
              is_binary(current.project_id)

          # An active sample after the full idle threshold closes the preceding
          # session first, even if the final idle heartbeat was not at the boundary.
          {acc, open, closed} =
            close_after_idle({acc, open, closed}, active?, source, at, epoch, current)

          {row, eligible} =
            sample(open, source, current.project_id, active?, at, epoch, current.last_seen_at_ms)

          acc = put_review(row, acc)
          {acc, include_eligible(eligible, row, closed), broken}
        else
          {acc, closed, broken}
        end
      end)

    {trim(rows), closed, broken}
  end

  defp sample(nil, source, project, true, at, epoch, mono) do
    row = %{
      "id" => Contract.digest({epoch, source, project, mono}),
      "source_id" => source,
      "project_id" => project,
      "started_at_ms" => at,
      "ended_at_ms" => at,
      "active_ms" => 0,
      "idle_at_ms" => nil,
      "phase" => "active",
      "reason" => nil,
      "revision" => 1
    }

    {row, false}
  end

  defp sample(nil, _, _, _, _, _, _), do: {nil, false}

  defp sample(row, _, _, active?, at, _, _) do
    at = max(at, row["ended_at_ms"])
    elapsed = at - row["ended_at_ms"]

    row =
      if row["phase"] == "active", do: Map.update!(row, "active_ms", &(&1 + elapsed)), else: row

    idle_at = if active?, do: nil, else: row["idle_at_ms"] || at

    row =
      row
      |> Map.merge(%{
        "ended_at_ms" => at,
        "idle_at_ms" => idle_at,
        "phase" => if(active?, do: "active", else: "idle")
      })
      |> bump()

    if idle_at && at - idle_at >= @idle_ms do
      {close(row, "idle"), row["active_ms"] >= @minimum_ms}
    else
      {row, false}
    end
  end

  defp bump(row), do: Map.update!(row, "revision", &(&1 + 1))

  defp close(row, reason),
    do: row |> Map.merge(%{"phase" => "closed", "reason" => reason}) |> bump()

  defp trim(rows) do
    rows
    |> Map.values()
    |> Enum.sort_by(
      fn row ->
        {row["phase"] != "closed", row["ended_at_ms"], row["id"]}
      end,
      :desc
    )
    |> Enum.take(@limit)
    |> Map.new(&{&1["id"], &1})
  end

  def history(rows, project) do
    rows
    |> Map.values()
    |> Enum.filter(&(&1["project_id"] == project))
    |> Enum.sort_by(&{&1["ended_at_ms"], &1["id"]}, :desc)
  end

  def latest(rows, project), do: List.first(history(rows, project))

  def latest_closed(rows, project),
    do: Enum.find(history(rows, project), &(&1["phase"] == "closed"))

  def eligible?(row),
    do: row["phase"] == "closed" and row["reason"] == "idle" and row["active_ms"] >= @minimum_ms

  def scope(row, kind) do
    %{
      "version" => 1,
      "session_id" => row["id"],
      "project_id" => row["project_id"],
      "source_id" => row["source_id"],
      "started_at_ms" => row["started_at_ms"],
      "ended_at_ms" => row["ended_at_ms"],
      "active_ms" => row["active_ms"],
      "reason" => row["reason"] || "manual_cutoff",
      "revision" => row["revision"],
      "kind" => kind
    }
  end

  def key(scope),
    do:
      "review-" <>
        binary_part(
          Contract.digest({scope["session_id"], scope["revision"], scope["kind"]}),
          0,
          48
        )

  def evidence(scope, projection, fresh? \\ false) do
    activity =
      fact(
        "activity",
        "activity",
        scope["source_id"],
        scope["ended_at_ms"],
        "observed",
        "Operator-pinned project; approximately #{div(scope["active_ms"], 60_000)} minutes of recent-input activity. This does not identify work, files or intent."
      )

    scan = get_in(projection, ["facts", "scan"])

    git =
      if scan && (fresh? or scan["scanned_at_ms"] <= scope["ended_at_ms"]) do
        [
          fact(
            "git",
            "git",
            "project.scan",
            scan["scanned_at_ms"],
            if(fresh?, do: "fresh", else: "prior"),
            "Git branch #{scan["branch"] || "detached/unknown"}; staged #{scan["staged"]}, modified #{scan["modified"]}, untracked #{scan["untracked"]}, conflicts #{scan["conflicted"]}. Counts are a snapshot, not work performed."
          )
        ]
      else
        []
      end

    checkpoint = projection["checkpoint"]

    saved =
      if checkpoint && checkpoint["created_at_ms"] <= scope["ended_at_ms"] do
        [
          fact(
            "checkpoint",
            "checkpoint",
            "checkpoint.save",
            checkpoint["created_at_ms"],
            "approved",
            "An approved checkpoint exists (#{checkpoint["id"]})."
          )
          |> Map.put("record_id", checkpoint["id"])
        ]
      else
        []
      end

    [activity] ++ git ++ saved
  end

  def fact(id, kind, source, at, freshness, text),
    do: %{
      "id" => id,
      "kind" => kind,
      "source" => source,
      "observed_at_ms" => at,
      "freshness" => freshness,
      "text" => text
    }

  def deterministic(scope, evidence) do
    note = Enum.find(evidence, &(&1["id"] == "note"))

    %{
      "handoff" =>
        if(note,
          do:
            "The operator supplied a note; see the cited evidence. Recent input does not verify work.",
          else:
            "Recent input was observed for the pinned project. The actual task and stopping point are unknown."
        ),
      "next_step" =>
        if(Enum.any?(evidence, &(&1["id"] == "checkpoint")),
          do: "Read your last approved checkpoint and choose the next task.",
          else: "Review the checkout and write a short note about where you stopped."
        ),
      "facts" => Enum.map(evidence, &%{"text" => &1["text"], "evidence_ids" => [&1["id"]]}),
      "insufficient_evidence" => true,
      "coverage_reason" => scope["reason"]
    }
  end

  def schema do
    %{
      "type" => "object",
      "additionalProperties" => false,
      "required" => ~w(handoff next_step facts insufficient_evidence),
      "properties" => %{
        "handoff" => %{"type" => "string", "maxLength" => 600},
        "next_step" => %{"type" => "string", "maxLength" => 300},
        "insufficient_evidence" => %{"type" => "boolean"},
        "facts" => %{
          "type" => "array",
          "minItems" => 1,
          "maxItems" => 6,
          "items" => %{
            "type" => "object",
            "additionalProperties" => false,
            "required" => ~w(text evidence_ids),
            "properties" => %{
              "text" => %{"type" => "string", "maxLength" => 350},
              "evidence_ids" => %{
                "type" => "array",
                "minItems" => 1,
                "maxItems" => 6,
                "items" => %{"type" => "string"}
              }
            }
          }
        }
      }
    }
  end

  def validate_result(value, evidence) do
    ids = Enum.map(evidence, & &1["id"])

    valid =
      valid_review_result?(value) and
        Enum.all?(value["facts"], fn f ->
          valid_fact?(f) and
            Enum.all?(f["evidence_ids"], &(&1 in ids))
        end) and (length(ids) > 1 or value["insufficient_evidence"])

    if valid, do: {:ok, value}, else: {:error, :invalid_review_result}
  end

  defp text?(value, limit),
    do:
      Contract.text?(value, limit) and String.trim(value) != "" and
        not Regex.match?(~r/[\x00-\x1f\x7f]/u, value)

  defp valid_review_fields?(row, id) do
    Contract.keys?(row, @fields) and row["id"] == id and
      Enum.all?(~w(id source_id project_id), &Contract.id?(row[&1])) and
      Enum.all?(~w(started_at_ms ended_at_ms), &Contract.utc_ms?(row[&1])) and
      row["ended_at_ms"] >= row["started_at_ms"] and
      is_integer(row["active_ms"]) and row["active_ms"] >= 0
  end

  defp include_eligible(eligible, ended, closed) do
    if(eligible, do: [ended | closed], else: closed)
  end

  defp valid_review_result?(value) do
    Contract.keys?(value, ~w(handoff next_step facts insufficient_evidence)) and
      text?(value["handoff"], 600) and text?(value["next_step"], 300) and
      is_boolean(value["insufficient_evidence"]) and is_list(value["facts"]) and
      length(value["facts"]) in 1..6
  end

  defp valid_fact?(f) do
    Contract.keys?(f, ~w(text evidence_ids)) and text?(f["text"], 350) and
      is_list(f["evidence_ids"]) and length(f["evidence_ids"]) in 1..6 and
      Enum.uniq(f["evidence_ids"]) == f["evidence_ids"]
  end

  defp put_review(row, acc) do
    if row, do: Map.put(acc, row["id"], row), else: acc
  end

  defp open_review(acc, source) do
    Enum.find_value(acc, fn {_, row} ->
      if row["source_id"] == source and row["phase"] != "closed", do: row
    end)
  end

  defp gap?(previous, current) do
    previous.generation != current.generation or current.generation == nil or
      previous.missing != current.missing or current.session in [:locked, :unknown]
  end

  defp changed_project?(previous, current, open) do
    (current.session == :active and not is_nil(previous.project_id) and
       current.project_id != previous.project_id) or
      (not is_nil(open) and not is_nil(current.project_id) and
         current.project_id != open["project_id"])
  end

  defp new_sample?(previous, current) do
    current.generation != nil and
      (previous.generation != current.generation or
         previous.last_sequence != current.last_sequence)
  end

  defp close_interrupted(acc, open, gap?, changed?) do
    if open && (gap? or changed?) do
      row = close(open, if(changed?, do: "scope_changed", else: "gap"))
      {Map.put(acc, row["id"], row), nil}
    else
      {acc, open}
    end
  end

  defp close_after_idle({acc, open, closed}, active?, source, at, epoch, current) do
    if active? and not is_nil(open) and open["phase"] == "idle" and
         at - open["idle_at_ms"] >= @idle_ms do
      {ended, eligible} =
        sample(open, source, nil, false, at, epoch, current.last_seen_at_ms)

      {Map.put(acc, ended["id"], ended), nil, include_eligible(eligible, ended, closed)}
    else
      {acc, open, closed}
    end
  end
end
