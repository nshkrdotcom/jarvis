defmodule Jarvis.Core.WorldModel.WorkMemory do
  @moduledoc "Bounded, evidence-linked longitudinal recall. Resource threads are projections of retained originals, not generated identities."
  alias Jarvis.Contract

  @stop ~w(a an and are as at be by can could did do does for from had has have how i in is it me my of on or our please show tell that the their them there these this those to was were what when where which who why will with would you your about work project changes changed current latest earlier prior)

  def terms(question) do
    Regex.scan(~r/[\p{L}\p{N}_]{2,64}/u, String.downcase(question))
    |> List.flatten()
    |> Enum.reject(&(&1 in @stop))
    |> Enum.uniq()
    |> Enum.take(8)
  end

  def retrieval_question(question, prior) do
    if is_binary(prior) and
         (length(terms(question)) < 3 or
            Regex.match?(~r/\b(it|that|those|them|then|previous)\b/i, question)),
       do: question <> " " <> prior,
       else: question
  end

  # These are observed UTC dates, not inferred working hours or Git author dates.
  def time_filter(rows, question, now) do
    day = div(now, 86_400_000) * 86_400_000

    cond do
      Regex.match?(~r/\byesterday\b/i, question) ->
        Enum.filter(
          rows,
          &(&1["observed_at_ms"] >= day - 86_400_000 and &1["observed_at_ms"] < day)
        )

      Regex.match?(~r/\btoday\b/i, question) ->
        Enum.filter(rows, &(&1["observed_at_ms"] >= day))

      true ->
        rows
    end
  end

  def at("work", row), do: row["observed_at_ms"]
  def at("interpretation", row), do: row["created_at_ms"]
  def key(kind, row), do: {at(kind, row), row["id"]}
  def anchor(row), do: get_in(row, ["context", "evidence", Access.at(0)])

  def hot(ledger, project, "work"),
    do:
      Enum.filter(
        ledger["work_samples"],
        &(&1["project_id"] == project and &1["data"]["source_id"] == "checkout")
      )

  def hot(ledger, project, "interpretation") do
    ledger["world_knowledge"]
    |> Map.values()
    |> Enum.filter(fn row ->
      row["project_id"] == project and get_in(row, ["context", "purpose"]) == "interpret_work" and
        get_in(anchor(row), ["data", "source_id"]) == "checkout"
    end)
  end

  def text("work", row),
    do:
      Enum.join(
        Enum.filter(
          [row["data"]["label"], row["data"]["commit"], row["data"]["text"]],
          &is_binary/1
        ),
        "\n"
      )

  def text("interpretation", row),
    do:
      Enum.join(
        Enum.filter(
          [
            get_in(row, ["result", "summary", "text"]),
            get_in(anchor(row), ["data", "label"]),
            get_in(anchor(row), ["data", "text"]),
            row["reason"]
          ],
          &is_binary/1
        ),
        "\n"
      )

  def matches?(kind, row, term),
    do: term == "" or String.contains?(String.downcase(text(kind, row)), String.downcase(term))

  def page(kind, hot, cold, term, before, limit) do
    rows =
      (hot ++ cold)
      |> Enum.uniq_by(& &1["id"])
      |> Enum.filter(&(matches?(kind, &1, term) and (is_nil(before) or key(kind, &1) < before)))
      |> Enum.sort_by(&key(kind, &1), :desc)
      |> Enum.take(limit + 1)

    selected = Enum.take(rows, limit)

    %{
      "records" => selected,
      "next" => if(length(rows) > limit, do: key(kind, List.last(selected))),
      "kind" => kind
    }
  end

  def resource_paths(row) do
    data = row["data"]

    if data["representation"] == "git_commit" do
      Regex.scan(~r/^Resource: ([A-Za-z0-9_-][A-Za-z0-9_.\/ -]{0,127})\r?$/m, data["text"],
        capture: :all_but_first
      )
      |> List.flatten()
      |> Enum.uniq()
    else
      if data["representation"] in ~w(git_diff file_excerpt git_context git_status),
        do: [data["label"]],
        else: []
    end
  end

  def threads(rows, workspace) do
    rows
    |> Enum.flat_map(fn row -> Enum.map(resource_paths(row), &{&1, row}) end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.map(fn {label, evidence} ->
      evidence = Enum.sort_by(evidence, &key("work", &1), :desc)
      latest = hd(evidence)

      resource =
        Base.encode16(
          :crypto.hash(:sha256, latest["project_id"] <> ":" <> String.downcase(label)),
          case: :lower
        )

      active =
        case workspace do
          %{"complete" => true, "resources" => resources} ->
            if resource in resources, do: "changed", else: "not_observed_changed"

          _ ->
            "unknown"
        end

      %{
        "id" => Contract.digest({latest["project_id"], resource}),
        "project_id" => latest["project_id"],
        "label" => label,
        "state" => active,
        "observations" => length(evidence),
        "last_observed_at_ms" => latest["observed_at_ms"],
        "evidence_ids" => Enum.take(Enum.map(evidence, & &1["id"]), 12),
        "latest_commit" => latest["data"]["commit"]
      }
    end)
    |> Enum.sort_by(&{&1["last_observed_at_ms"], &1["id"]}, :desc)
    |> Enum.take(24)
  end

  def select(rows, interpretations, corrections, question) do
    words = terms(question)

    rows =
      rows
      |> Enum.uniq_by(& &1["id"])
      |> Enum.sort_by(
        fn row ->
          related = Enum.filter(interpretations, &(&1["context"]["anchor_id"] == row["id"]))

          commentary =
            Enum.map_join(related, "\n", fn r ->
              text("interpretation", r) <> " " <> (get_in(corrections, [r["id"], "text"]) || "")
            end)

          content = String.downcase(text("work", row) <> " " <> commentary)
          matches = Enum.count(words, &String.contains?(content, &1))
          {matches, row["observed_at_ms"], row["id"]}
        end,
        :desc
      )

    # Preserve a chronology, including a prior observation of a relevant
    # resource; do not let many pages of one commit monopolize recall.
    {selected, _} =
      Enum.reduce(rows, {[], %{}}, fn row, {acc, counts} ->
        group = {row["project_id"], row["data"]["commit"] || row["data"]["label"]}

        if length(acc) < 7 and Map.get(counts, group, 0) < 3,
          do: {acc ++ [row], Map.update(counts, group, 1, &(&1 + 1))},
          else: {acc, counts}
      end)

    selected
    |> Enum.with_index(1)
    |> Enum.map(fn {row, index} ->
      related =
        interpretations
        |> Enum.filter(&(&1["status"] == "accepted" and &1["context"]["anchor_id"] == row["id"]))
        |> Enum.sort_by(&key("interpretation", &1), :desc)
        |> List.first()

      correction = if related, do: corrections[related["id"]], else: nil

      %{
        "ref" => "e#{index}",
        "id" => row["id"],
        "project_id" => row["project_id"],
        "observed_at_ms" => row["observed_at_ms"],
        "label" => row["data"]["label"],
        "representation" => row["data"]["representation"],
        "commit" => row["data"]["commit"],
        "complete" => row["data"]["complete"],
        "text" => bounded(row["data"]["text"], 2400),
        "interpretation" =>
          if(related, do: bounded(get_in(related, ["result", "summary", "text"]), 700)),
        "verification" =>
          if(row["data"]["representation"] == "verification",
            do: Map.take(row["data"], ~w(check outcome run_id))
          ),
        "interpretation_id" => if(related, do: related["id"]),
        "correction" => if(correction, do: correction["text"])
      }
    end)
  end

  defp bounded(nil, _), do: nil

  defp bounded(text, limit) do
    if byte_size(text) <= limit, do: text, else: prefix(text, limit) <> " [recall excerpt]"
  end

  defp prefix(text, limit) do
    value = binary_part(text, 0, limit)
    if String.valid?(value), do: value, else: prefix(text, limit - 1)
  end

  def answer_schema(packet) do
    %{
      "type" => "object",
      "additionalProperties" => false,
      "required" => ~w(answer evidence_refs),
      "properties" => %{
        "answer" => %{"type" => "string", "maxLength" => 3000},
        "evidence_refs" => %{
          "type" => "array",
          "minItems" => 1,
          "maxItems" => length(packet),
          "items" => %{"type" => "string", "enum" => Enum.map(packet, & &1["ref"])}
        }
      }
    }
  end

  def answer(packet, %{"answer" => text, "evidence_refs" => refs} = data) do
    if Contract.keys?(data, ~w(answer evidence_refs)) and Contract.text?(text, 3000) and
         is_list(refs) and refs != [] and Enum.uniq(refs) == refs and
         Enum.all?(refs, fn ref -> Enum.any?(packet, &(&1["ref"] == ref)) end) do
      {:ok,
       %{
         "status" => "answered",
         "answer" => text,
         "citations" => packet |> Enum.filter(&(&1["ref"] in refs)) |> Enum.map(&citation/1),
         "basis" => "local_model_interpretation"
       }}
    else
      {:error, :invalid_work_answer}
    end
  end

  def answer(_, _), do: {:error, :invalid_work_answer}

  def fallback(packet, reason) do
    if packet == [] do
      %{
        "status" => "unavailable",
        "basis" => "retained_evidence",
        "answer" => "No matching authorized retained work evidence was found.",
        "citations" => [],
        "reason" => to_string(reason)
      }
    else
      lines =
        Enum.map(packet, fn row ->
          row["label"] <>
            ": " <>
            (row["correction"] || row["interpretation"] || bounded(row["text"], 300)) <>
            " [" <> row["ref"] <> "]"
        end)

      %{
        "status" => "answered",
        "basis" => "retained_evidence",
        "answer" =>
          "Retained observations (not a generated answer or verification):\n" <>
            Enum.join(lines, "\n"),
        "citations" => Enum.map(packet, &citation/1),
        "reason" => to_string(reason)
      }
    end
  end

  defp citation(row),
    do:
      Map.take(
        row,
        ~w(ref id project_id observed_at_ms label representation commit complete interpretation_id verification)
      )
end
