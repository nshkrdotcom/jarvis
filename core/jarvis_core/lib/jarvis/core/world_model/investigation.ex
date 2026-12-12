defmodule Jarvis.Core.WorldModel.Investigation do
  @moduledoc "Deterministic follow-up of clipped, already admitted checkout evidence. No model-selected paths or operations."
  alias Jarvis.{Contract, Observation}
  alias Jarvis.Core.WorldModel.Knowledge

  @reasons ~w(resource_withheld resource_changed resource_unavailable history_not_current_first_parent output_limit work_permission_denied working_snapshot_changed invalid_chunk)

  def normalize(ledger), do: Map.put_new(ledger, "checkout_investigations", %{})

  def valid?(ledger) do
    is_map(ledger["checkout_investigations"]) and
      Enum.all?(ledger["checkout_investigations"], fn {id, row} ->
        valid_request_fields?(id, row, ledger) and
          (is_nil(row["digest"]) or digest?(row["digest"])) and
          row["status"] in ~w(pending complete failed) and
          (is_nil(row["reason"]) or row["reason"] in @reasons) and Contract.utc_ms?(row["at_ms"])
      end)
  end

  defp digest?(s), do: is_binary(s) and Regex.match?(~r/\A[0-9a-f]{64}\z/, s)

  # Only exact Resource headers emitted by the producer can select a commit
  # path. Untrusted diff text and model prose cannot construct a request.
  def requests(row) do
    data = row["data"]

    if data["source_id"] == "checkout" and data["complete"] == false do
      paths =
        patches(data)

      for path <- Enum.uniq(paths),
          Contract.text?(path, 128),
          Regex.match?(~r/\A[A-Za-z0-9_-][A-Za-z0-9_.\/ -]*\z/, path) do
        %{
          "id" => Contract.digest({row["id"], path}),
          "project_id" => row["project_id"],
          "anchor" => row["id"],
          "label" => path,
          "commit" => data["commit"],
          "representation" => data["representation"],
          "expected_digest" =>
            if(data["representation"] != "git_commit", do: data["content_sha256"]),
          "offset" => 0,
          "total" => nil,
          "digest" => nil
        }
      end
    else
      []
    end
  end

  defp outstanding(ledger, row) do
    Enum.flat_map(requests(row), fn request ->
      case ledger["checkout_investigations"][request["id"]] do
        nil ->
          [request]

        %{"status" => "pending"} = receipt ->
          [Map.merge(request, Map.take(receipt, ~w(offset total digest)))]

        _ ->
          []
      end
    end)
  end

  def next(ledger, project) do
    ledger["work_samples"]
    |> Enum.filter(&(&1["project_id"] == project))
    |> Enum.sort_by(fn row ->
      {if(row["data"]["commit"] == ledger["checkout_frontiers"][project], do: 0, else: 1),
       -row["observed_at_ms"], row["id"]}
    end)
    |> Enum.find_value(fn row -> List.first(outstanding(ledger, row)) end)
  end

  def protected?(ledger, row), do: outstanding(ledger, row) != []

  def status(ledger, project) do
    receipts =
      ledger["checkout_investigations"]
      |> Map.values()
      |> Enum.filter(&(&1["project_id"] == project))

    %{
      "pending" => Enum.count(receipts, &(&1["status"] == "pending")),
      "complete" => Enum.count(receipts, &(&1["status"] == "complete")),
      "failed" => Enum.count(receipts, &(&1["status"] == "failed")),
      "next" => next(ledger, project) != nil,
      "questions" =>
        ledger["work_samples"]
        |> Enum.filter(&(&1["project_id"] == project))
        |> Enum.flat_map(&requests/1)
        |> Enum.uniq_by(& &1["id"])
        |> Enum.take(24)
        |> Enum.map(fn request ->
          receipt = ledger["checkout_investigations"][request["id"]] || %{}

          fragments =
            for row <- ledger["work_samples"],
                row["project_id"] == project and row["data"]["request_id"] == request["id"],
                do: row["id"]

          %{
            "id" => request["id"],
            "anchor" => request["anchor"],
            "label" => request["label"],
            "question" => "What was omitted from the observed resource?",
            "status" => receipt["status"] || "open",
            "reason" => receipt["reason"],
            "offset" => receipt["offset"] || 0,
            "total" => receipt["total"],
            "evidence_ids" => fragments
          }
        end),
      "recent_failures" =>
        receipts
        |> Enum.filter(&(&1["status"] == "failed"))
        |> Enum.sort_by(& &1["at_ms"], :desc)
        |> Enum.take(5)
        |> Enum.map(&Map.take(&1, ~w(anchor reason at_ms)))
    }
  end

  def observation?(data) do
    Contract.keys?(data, [:project_id, :previous, :request_id, :sample, :reason]) and
      Contract.id?(data.project_id) and Observation.revision?(data.previous) and
      Contract.id?(data.request_id) and
      if is_nil(data.sample),
        do: is_atom(data.reason) and Atom.to_string(data.reason) in @reasons,
        else:
          is_nil(data.reason) and Observation.work_sample?(data.sample) and
            data.sample["representation"] == "git_context"
  end

  def reason(reason) when is_atom(reason) do
    if Atom.to_string(reason) in @reasons, do: reason, else: :resource_unavailable
  end

  def reason(_), do: :resource_unavailable

  def admit(ledger, data, source, now) do
    request =
      ledger["work_samples"]
      |> Enum.filter(&(&1["project_id"] == data.project_id))
      |> Enum.find_value(fn row ->
        Enum.find(outstanding(ledger, row), &(&1["id"] == data.request_id))
      end)

    cond do
      ledger["checkout_frontiers"][data.project_id] != data.previous ->
        {:error, :checkout_frontier_changed}

      is_nil(request) ->
        {:error, :investigation_changed}

      is_nil(data.sample) ->
        {:ok,
         save(
           ledger,
           request,
           request["offset"],
           request["total"],
           request["digest"],
           "failed",
           Atom.to_string(data.reason),
           now
         )}

      true ->
        sample = data.sample

        admit_sample(sample, request, ledger, data, source, now)
    end
  end

  defp save(ledger, request, offset, total, digest, status, reason, now) do
    put_in(ledger, ["checkout_investigations", request["id"]], %{
      "project_id" => request["project_id"],
      "anchor" => request["anchor"],
      "offset" => offset,
      "total" => total,
      "digest" => digest,
      "status" => status,
      "reason" => reason,
      "at_ms" => now
    })
  end

  def forget(ledger, project),
    do:
      update_in(
        ledger,
        ["checkout_investigations"],
        &Map.reject(&1, fn {_, row} -> row["project_id"] == project end)
      )

  defp valid_request_fields?(id, row, ledger) do
    Contract.id?(id) and
      Contract.keys?(row, ~w(project_id anchor offset total digest status reason at_ms)) and
      Map.has_key?(ledger["projects"], row["project_id"]) and Contract.id?(row["anchor"]) and
      is_integer(row["offset"]) and row["offset"] in 0..262_144 and
      valid_total?(row)
  end

  defp parse_patch(part) do
    case String.split(part, "\n", parts: 2) do
      [path, patch] -> if String.contains?(patch, "\n[omitted]\n"), do: [path], else: []
      _ -> []
    end
  end

  defp admit_sample(sample, request, ledger, data, source, now) do
    if matching_request?(sample, request) and
         (is_nil(request["total"]) or request["total"] == sample["total_bytes"]) and
         (is_nil(request["digest"]) or request["digest"] == sample["content_sha256"]) and
         (is_nil(request["expected_digest"]) or
            request["expected_digest"] == sample["content_sha256"]) do
      with {:ok, next} <-
             Knowledge.record_checkout_work(ledger, data.project_id, sample, source, now) do
        offset = sample["offset"] + byte_size(sample["text"])
        status = completion_status(offset, sample)

        {:ok,
         save(
           next,
           request,
           offset,
           sample["total_bytes"],
           sample["content_sha256"],
           status,
           nil,
           now
         )}
      end
    else
      {:error, :investigation_changed}
    end
  end

  defp patches(data) do
    case data["representation"] do
      "git_commit" ->
        Regex.split(~r/^Resource: /m, data["text"])
        |> Enum.drop(1)
        |> Enum.flat_map(fn part ->
          parse_patch(part)
        end)

      kind when kind in ["git_diff", "file_excerpt"] ->
        [data["label"]]

      _ ->
        []
    end
  end

  defp valid_total?(row) do
    is_nil(row["total"]) or
      (is_integer(row["total"]) and row["total"] in 1..262_144 and
         row["offset"] <= row["total"])
  end

  defp completion_status(offset, sample) do
    if offset == sample["total_bytes"], do: "complete", else: "pending"
  end

  defp matching_request?(sample, request) do
    sample["request_id"] == request["id"] and sample["anchor_id"] == request["anchor"] and
      sample["label"] == request["label"] and sample["commit"] == request["commit"] and
      sample["offset"] == request["offset"] and
      sample["resource_id"] ==
        Base.encode16(
          :crypto.hash(
            :sha256,
            request["id"] <> ":" <> Integer.to_string(request["offset"])
          ),
          case: :lower
        )
  end
end
