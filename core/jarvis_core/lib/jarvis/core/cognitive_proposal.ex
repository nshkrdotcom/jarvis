defmodule Jarvis.Core.CognitiveProposal do
  @moduledoc "Closed interpretation proposal; task references and support are request-local."
  @fields ~w(activity stage objective resource blocker significance)
  @stages ~w(inspect edit attempt diagnose retry verify research abandon unknown)
  @confidence ~w(low medium high)
  @new Enum.map(1..16, &"new#{&1}")

  def schema(refs, candidates \\ []) do
    text = %{"type" => "string", "maxLength" => 512}
    subject = %{"type" => "string", "enum" => @new ++ candidates}
    target = %{"enum" => [nil | candidates]}
    confidence = %{"type" => "string", "enum" => @confidence}

    citations = %{
      "type" => "array",
      "minItems" => 1,
      "maxItems" => 8,
      "items" => %{"type" => "string", "enum" => refs}
    }

    common = %{"subject_ref" => subject, "confidence" => confidence, "refs" => citations}

    object(%{
      "changes" =>
        array(
          object(
            Map.merge(common, %{
              "operation" => %{"const" => "assert"},
              "field" => %{"enum" => @fields},
              "value" => text
            })
          ),
          16
        ),
      "links" =>
        array(
          object(
            Map.merge(common, %{
              "kind" => %{"enum" => ~w(independent resume child)},
              "target_ref" => target
            })
          ),
          16
        ),
      "alternatives" =>
        array(
          object(
            Map.merge(common, %{"target_ref" => target, "activity" => text, "question" => text})
          ),
          4
        ),
      "questions" =>
        array(
          object(%{
            "subject_ref" => subject,
            "question_ref" => %{"type" => "null"},
            "text" => text,
            "missing_fact" => text,
            "refs" => citations
          }),
          4
        )
    })
  end

  defp array(items, max), do: %{"type" => "array", "items" => items, "maxItems" => max}

  defp object(properties),
    do: %{
      "type" => "object",
      "properties" => properties,
      "required" => Map.keys(properties),
      "additionalProperties" => false
    }

  def button_schema(refs) do
    object(%{"retry" => button_refs(refs, 3), "queued" => button_refs(refs, 2)})
  end

  defp button_refs(refs, count) do
    %{
      "oneOf" =>
        for n <- [0, count] do
          %{
            "type" => "array",
            "minItems" => n,
            "maxItems" => n,
            "items" => %{"type" => "string", "enum" => refs}
          }
        end
    }
  end

  def validate(value, %{model: %{"purpose" => "interpret_buttons", "events" => events}} = packet) do
    ordered = Enum.map(events, & &1.ref)
    attempts = if List.last(events).role == "queue_ack", do: Enum.drop(ordered, -1), else: ordered

    with %{"retry" => retry, "queued" => queued} when map_size(value) == 2 <- value,
         true <- supported_button?(packet, "retry", retry, Enum.take(attempts, -3)),
         true <- supported_button?(packet, "queued", queued, Enum.take(ordered, -2)) do
      changes =
        for {field, text, refs} <- [
              {"stage", "retry", retry},
              {"activity", "Control reported queued. Completion unknown.", queued}
            ],
            refs != [] do
          %{
            "field" => field,
            "value" => text,
            "refs" => refs,
            "subject_ref" => "new1",
            "confidence" => "medium",
            "operation" => "assert"
          }
        end

      proposal = %{"changes" => changes, "links" => [], "alternatives" => [], "questions" => []}

      # Only independently checked sequences receive these tags. Free text
      # and owner declarations cannot manufacture a measured relation.
      with {:ok, accepted} <- validate_proposal(proposal, packet) do
        {:ok,
         update_in(
           accepted["changes"],
           &Enum.map(&1, fn change ->
             relation = if change["field"] == "activity", do: "queued", else: "retry"
             Map.put(change, "relation", relation)
           end)
         )}
      end
    else
      _ -> {:error, :unsupported_proposal}
    end
  end

  def validate(value, packet), do: validate_proposal(value, packet)

  defp supported_button?(_, _, [], _), do: true

  defp supported_button?(packet, kind, refs, expected) do
    refs == expected and %{"kind" => kind, "refs" => refs} in packet.relations
  end

  defp validate_proposal(
         %{
           "changes" => changes,
           "links" => links,
           "alternatives" => alternatives,
           "questions" => questions
         } = value,
         %{refs: refs} = packet
       )
       when map_size(value) == 4 do
    candidates = Map.get(packet, :candidates, %{})
    primary = Map.get(packet, :primary_refs, Map.keys(refs))

    context = %{
      refs: refs,
      candidates: candidates,
      primary: primary,
      relations: Map.get(packet, :relations, [])
    }

    with true <- Enum.all?([changes, links, alternatives, questions], &is_list/1),
         true <-
           length(changes) + length(links) <= 16 and length(alternatives) <= 4 and
             length(questions) <= 4,
         true <- Enum.all?(changes, &change?(&1, context)),
         true <- Enum.all?(links, &link?(&1, context)),
         true <- Enum.all?(alternatives, &alternative?(&1, context)),
         true <- Enum.all?(questions, &question?(&1, context)),
         true <- Enum.uniq_by(changes, &{&1["subject_ref"], &1["field"]}) == changes,
         true <- Enum.uniq_by(links, & &1["subject_ref"]) == links do
      {:ok, Map.put(value, "basis", "inferred")}
    else
      _ -> {:error, :unsupported_proposal}
    end
  end

  defp validate_proposal(_, _), do: {:error, :invalid_proposal}

  defp change?(%{"operation" => "assert", "field" => field, "value" => value} = item, c)
       when map_size(item) == 6 do
    field in @fields and text?(value) and common?(item, c) and
      sufficient?(field, value, item["refs"], c)
  end

  defp change?(_, _), do: false

  defp link?(%{"kind" => "independent", "target_ref" => nil, "subject_ref" => s} = item, c)
       when map_size(item) == 5,
       do: s in @new and common?(item, c)

  defp link?(%{"kind" => "resume", "target_ref" => s, "subject_ref" => s} = item, c)
       when map_size(item) == 5,
       do: Map.has_key?(c.candidates, s) and common?(item, c)

  defp link?(%{"kind" => "child", "target_ref" => target, "subject_ref" => s} = item, c)
       when map_size(item) == 5,
       do: s in @new and candidate_cited?(target, item["refs"], c) and common?(item, c)

  defp link?(_, _), do: false

  defp alternative?(
         %{"target_ref" => target, "activity" => activity, "question" => question} = item,
         c
       )
       when map_size(item) == 6,
       do:
         (is_nil(target) or candidate_cited?(target, item["refs"], c)) and common?(item, c) and
           text?(activity) and text?(question)

  defp alternative?(_, _), do: false

  defp question?(
         %{
           "subject_ref" => subject,
           "question_ref" => nil,
           "text" => text,
           "missing_fact" => missing,
           "refs" => citations
         } = item,
         c
       )
       when map_size(item) == 5,
       do: subject?(subject, citations, c) and text?(text) and text?(missing)

  defp question?(_, _), do: false

  defp common?(%{"subject_ref" => subject, "confidence" => confidence, "refs" => citations}, c),
    do: confidence in @confidence and subject?(subject, citations, c)

  defp common?(_, _), do: false

  defp subject?(subject, citations, c) do
    citations?(citations, c.refs) and Enum.any?(citations, &(&1 in c.primary)) and
      (subject in @new or candidate_cited?(subject, citations, c))
  end

  defp candidate_cited?(target, citations, c) when is_list(citations) do
    case c.candidates[target] do
      %{evidence: evidence} -> Enum.any?(citations, &(&1 in evidence and &1 not in c.primary))
      _ -> false
    end
  end

  defp candidate_cited?(_, _, _), do: false
  defp text?(s), do: is_binary(s) and byte_size(s) in 1..512 and String.valid?(s)

  defp citations?(citations, refs),
    do:
      is_list(citations) and length(citations) in 1..8 and
        Enum.uniq(citations) == citations and Enum.all?(citations, &Map.has_key?(refs, &1))

  # Completion remains independent of prose and model confidence. Retry is
  # admitted only by an explicit measured operation relationship in the packet.
  defp sufficient?("stage", stage, citations, context) when stage in @stages do
    kinds = Enum.map(citations, &context.refs[&1].kind)

    case stage do
      "edit" ->
        "editor.change" in kinds

      "attempt" ->
        "runner.case" in kinds

      "retry" ->
        Enum.any?(context.relations, fn relation ->
          relation["kind"] == "retry" and relation["refs"] == citations
        end)

      # A runner report can establish its own identified outcome, not a
      # desktop action's success or a task's completion.
      "verify" ->
        Enum.any?(citations, fn ref ->
          entry = context.refs[ref]

          verified_runner?(entry)
        end)

      "abandon" ->
        false

      _ ->
        true
    end
  end

  defp sufficient?("stage", _, _, _), do: false
  defp sufficient?(_, _, _, _), do: true

  defp verified_runner?(entry) do
    entry.kind == "runner.case" and
      match?(
        %{"run" => run, "revision" => revision, "outcome" => outcome}
        when is_binary(run) and is_binary(revision) and
               outcome in ["passed", "failed", "error"],
        Map.get(entry, :fields, %{})
      )
  end
end
