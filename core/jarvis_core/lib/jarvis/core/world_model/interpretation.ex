defmodule Jarvis.Core.WorldModel.Interpretation do
  @moduledoc """
  Validate an evidence-linked hypothesis against an exact supplied projection.
  Structured candidates can be retained as unverified interpretation. This
  module never grants authority or promotes model prose into assertions.
  """
  alias Jarvis.Contract
  alias Jarvis.Core.WorldModel.Query

  def hypothesis(%{"project_id" => project} = view, candidate) do
    with true <- Contract.keys?(candidate, ~w(statement evidence_ids)),
         true <- Contract.text?(candidate["statement"], 1024),
         {:ok, _} <- Query.resolve(view, candidate["evidence_ids"]) do
      annotation = %{
        "kind" => "hypothesis",
        "project_id" => project,
        "statement" => candidate["statement"],
        "evidence_ids" => Enum.sort(candidate["evidence_ids"]),
        "status" => "unverified"
      }

      {:ok, Map.put(annotation, "id", Contract.digest(annotation))}
    else
      _ -> {:error, :invalid_hypothesis}
    end
  end

  def hypothesis(_, _), do: {:error, :invalid_hypothesis}

  @doc "Closed model output schema. Short references are resolved into content-bound IDs."
  def schema do
    item = %{
      "type" => "object",
      "additionalProperties" => false,
      "required" => ~w(text evidence_refs),
      "properties" => %{
        "text" => %{"type" => "string", "minLength" => 1, "maxLength" => 512},
        "evidence_refs" => %{
          "type" => "array",
          "minItems" => 1,
          "maxItems" => 2,
          "items" => %{"type" => "string", "enum" => ["e1", "e2"]}
        }
      }
    }

    %{
      "type" => "object",
      "additionalProperties" => false,
      "required" => ~w(summary hypotheses),
      "properties" => %{
        "summary" => item,
        "hypotheses" => %{"type" => "array", "maxItems" => 3, "items" => item}
      }
    }
  end

  def model_input(context) do
    evidence =
      Enum.with_index(context["evidence"], 1)
      |> Enum.map(fn {e, n} -> Map.put(e, "ref", "e#{n}") end)

    Map.take(context, ~w(project_id purpose)) |> Map.put("evidence", evidence)
  end

  @doc "Translate request-local references; validate again against the exact frozen context."
  def reconcile(context, value) do
    refs =
      context["evidence"]
      |> Enum.with_index(1)
      |> Map.new(fn {e, n} -> {"e#{n}", e["id"]} end)

    with true <- Contract.keys?(value, ~w(summary hypotheses)),
         true <- is_list(value["hypotheses"]) and length(value["hypotheses"]) <= 3,
         {:ok, summary} <- resolve_item(value["summary"], refs),
         {:ok, hypotheses} <- resolve_items(value["hypotheses"], refs) do
      validate_result(context, %{"summary" => summary, "hypotheses" => hypotheses})
    else
      _ -> {:error, :invalid_interpretation}
    end
  end

  defp resolve_items(items, refs) do
    Enum.reduce_while(items, {:ok, []}, fn item, {:ok, acc} ->
      case resolve_item(item, refs) do
        {:ok, normalized} -> {:cont, {:ok, [normalized | acc]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, items} -> {:ok, Enum.reverse(items)}
      error -> error
    end
  end

  defp resolve_item(item, refs) do
    if Contract.keys?(item, ~w(text evidence_refs)) and is_list(item["evidence_refs"]) and
         length(item["evidence_refs"]) in 1..2 and
         Enum.all?(item["evidence_refs"], &Map.has_key?(refs, &1)) do
      {:ok,
       %{"text" => item["text"], "evidence_ids" => Enum.map(item["evidence_refs"], &refs[&1])}}
    else
      {:error, :invalid_interpretation}
    end
  end

  @doc "Validate persisted candidate knowledge, not truth or execution authority."
  def validate_result(context, value) do
    ids = Enum.map(context["evidence"], & &1["id"])

    valid =
      Contract.keys?(value, ~w(summary hypotheses)) and
        valid_item?(value["summary"], ids) and
        context["anchor_id"] in value["summary"]["evidence_ids"] and
        is_list(value["hypotheses"]) and length(value["hypotheses"]) <= 3 and
        Enum.all?(value["hypotheses"], &valid_item?(&1, ids))

    if valid, do: {:ok, value}, else: {:error, :invalid_interpretation}
  end

  defp valid_item?(item, ids) do
    Contract.keys?(item, ~w(text evidence_ids)) and Contract.text?(item["text"], 512) and
      String.trim(item["text"]) != "" and
      is_list(item["evidence_ids"]) and length(item["evidence_ids"]) in 1..2 and
      Enum.uniq(item["evidence_ids"]) == item["evidence_ids"] and
      Enum.all?(item["evidence_ids"], &(&1 in ids))
  end
end
