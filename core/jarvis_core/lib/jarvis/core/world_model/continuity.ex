defmodule Jarvis.Core.WorldModel.Continuity do
  @moduledoc "Presentation-only grouping of identical untouched model questions. No shared answers or authority."
  alias Jarvis.Contract

  @doc "Group only open, unedited model questions with identical text and original evidence sets."
  def question_groups(project, questions, plans) do
    planned = MapSet.new(plans, & &1["question_ref"]["id"])

    questions
    |> Enum.filter(fn question ->
      question["kind"] == "model_question" and question["status"] == "open" and
        question["revision"] == 0 and is_nil(question["last_acquisition"]) and
        Map.get(question, "acquired_evidence", []) == [] and
        not MapSet.member?(planned, question["question_id"])
    end)
    |> Enum.group_by(&{&1["text"], Enum.sort(&1["evidence_ids"])})
    |> Enum.flat_map(fn {{text, refs}, members} ->
      ids = members |> Enum.map(& &1["question_id"]) |> Enum.uniq() |> Enum.sort()

      case ids do
        [first, _ | _] ->
          [
            %{
              "id" => Contract.digest({:question_group, project, text, refs}),
              "basis" => "identical_text_and_evidence",
              "representative_id" => first,
              "question_ids" => ids,
              "evidence_ids" => refs,
              "text" => text
            }
          ]

        _ ->
          []
      end
    end)
    |> Enum.sort_by(& &1["id"])
  end

  @doc false
  def compact_questions(questions, groups) do
    membership =
      Map.new(for group <- groups, id <- group["question_ids"], do: {id, group})

    Enum.flat_map(questions, fn question ->
      case membership[question["question_id"]] do
        nil ->
          [question]

        %{"representative_id" => id} = group ->
          compact_question(question, id, group)
      end
    end)
  end

  defp compact_question(question, id, group) do
    if question["question_id"] == id do
      [Map.put(question, "equivalent_question_ids", group["question_ids"])]
    else
      []
    end
  end
end
