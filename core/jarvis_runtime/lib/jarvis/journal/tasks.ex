defmodule Jarvis.Journal.Tasks do
  @moduledoc "Stable task identities, eligible claim candidates and revision transactions."
  import Jarvis.Journal.SQL
  import Jarvis.Journal.Evidence

  def candidates(p, scope, [_, primary, _, _, _, time, _, resource] = observation, grants, route)
      when is_integer(time) do
    [[cut]] = query(p.db, "scope_cut", [scope])

    rows = query(p.db, "task_candidates", [scope, resource, time])

    Enum.flat_map(rows, fn [task, revision, artifact, _, current_revision, current_artifact] ->
      # Only disclose eligible individual claims, not the entire revision and
      # its transitive history. The current revision is a settlement fence.
      selected = query(p.db, "task_claims_at_cut", [scope, task, cut, time])

      claims = selected_claims(selected, p, scope, route, grants)

      prior =
        claims
        |> Enum.flat_map(& &1.support)
        |> Enum.filter(fn [_, id, _, _, _, t, _, _] = prior ->
          id != primary and is_integer(t) and t <= time and same_resource?(observation, prior)
        end)
        |> Enum.max_by(fn [ord, _, _, _, _, t, _, _] -> {t, ord} end, fn -> nil end)

      case prior do
        [_, id | _] ->
          claims = candidate_summary(claims, id)

          [
            %{
              task: task,
              revision: revision,
              artifact: artifact,
              current_revision: current_revision,
              current_artifact: current_artifact,
              original: id,
              retry_original: Enum.find_value(claims, & &1.retry_original),
              cut: cut,
              effective_us: time,
              inputs: Enum.map(claims, & &1.artifact),
              summary: Enum.map(claims, &%{"field" => &1.field, "value" => &1.value})
            }
          ]

        _ ->
          []
      end
    end)
  end

  def candidates(_, _, _, _, _), do: []

  # Only editor text bindings have a host-verified common document
  # identity across sources. Other resource names are source-local.
  defp same_resource?([_, _, _, source, _, _, _, resource], [_, _, _, source, _, _, _, resource]),
    do: true

  defp same_resource?(
         [_, _, "editor.change", _, "editor.text", _, _, resource],
         [_, _, "editor.change", _, "editor.text", _, _, resource]
       ),
       do: true

  defp same_resource?(_, _), do: false

  # The claim establishing the resource match must fit in the packet, even
  # if three other fields sort before it. Preserve retry evidence next.
  defp candidate_summary(claims, original) do
    claims
    |> Enum.sort_by(fn claim ->
      {not Enum.any?(claim.support, &(Enum.at(&1, 1) == original)), is_nil(claim.retry_original)}
    end)
    |> Enum.take(3)
  end

  def candidates_current?(p, scope, packet, grants, route) do
    [[cut]] = query(p.db, "scope_cut", [scope])

    Enum.all?(packet.candidates, fn {_, c} ->
      selected =
        query(p.db, "task_claims_at_cut", [scope, c.task, cut, c.effective_us])
        |> Enum.map(&List.last/1)

      query(p.db, "task_selected_revision", [scope, c.task]) == [
        [c.current_revision, c.current_artifact]
      ] and
        Enum.all?(c.inputs, fn claim ->
          claim in selected and
            current_lineage?(p, scope, claim, route, grants)
        end)
    end)
  end

  # Reuse only an explicitly supported request-local candidate. A historical
  # observation can add a revision but cannot replace a later current head.
  def reduce(db, scope, result_id, accepted, packet, occurred, recorded) do
    categories = ~w(changes links alternatives questions)

    subjects =
      categories |> Enum.flat_map(&accepted[&1]) |> Enum.map(& &1["subject_ref"]) |> Enum.uniq()

    for subject <- subjects do
      candidate = packet.candidates[subject]
      task = if candidate, do: candidate.task, else: id()

      body =
        Map.new(categories, fn category ->
          {category, Enum.filter(accepted[category], &(&1["subject_ref"] == subject))}
        end)

      originals =
        body
        |> Map.values()
        |> List.flatten()
        |> Enum.flat_map(& &1["refs"])
        |> Enum.map(&packet.refs[&1].id)
        |> Enum.uniq()

      [[number]] = query(db, "task_next_revision", [scope, task])

      historical =
        case query(db, "task_effective", [scope, task]) do
          [[previous]] when is_integer(previous) -> is_nil(occurred) or occurred < previous
          _ -> false
        end

      revision =
        derived(
          db,
          scope,
          "task.revision",
          "inferred",
          occurred,
          recorded,
          Map.merge(body, %{
            "task" => task,
            "revision" => number,
            "basis" => "inferred",
            "interpretation" => result_id,
            "historical" => historical
          }),
          [result_id | originals]
        )

      write(db, "task_revision_next", [scope, task, number, revision])

      for original <- originals,
          [_, _, _, _, _, _, _, resource] <- query(db, "original_info", [scope, original]),
          do: query(db, "task_resource", [scope, resource, revision])

      if candidate,
        do: query(db, "task_resource_copy", [revision, scope, candidate.artifact]),
        else: write(db, "task_current_create", [scope, task])

      # Every accepted claim is an immutable effective-time event. Late
      # observations contribute history without overwriting a later event.
      record_claims(db, scope, {task, revision}, body, packet, result_id, {occurred, recorded})

      record_questions(body, task, db, scope, occurred, recorded, result_id)

      unless historical do
        advance_task(candidate, db, number, scope, task)

        record_task_links(body, db, packet, scope, task, revision)
      end
    end
  end

  defp withdraw_changed_selection(db, scope, task, field) do
    key = task <> ":" <> field

    case query(db, "memory_selection", [scope, key]) do
      [[_, _, claim]] ->
        if query(db, "task_claim_selected", [scope, task, claim]) == [] do
          query(db, "memory_withdraw_selection", [scope, key])
          query(db, "memory_supersede", [scope, key])
        end

      _ ->
        :ok
    end
  end

  def list(p, scope, grants) do
    Enum.flat_map(query(p.db, "task_current_rows", [scope]), fn [task, status, revision] ->
      case visible(p, scope, revision, grants) do
        nil ->
          []

        body ->
          claims =
            visible_claims(p, scope, grants, query(p.db, "task_claim_rows", [scope, task]))

          questions =
            open_questions(p, scope, task, grants, nil, nil)

          [
            %{
              id: task,
              status: status,
              revision: revision,
              body: body,
              claims: claims,
              memory_choices: memory_choices(p, scope, grants, claims),
              undated:
                visible_claims(p, scope, grants, query(p.db, "task_undated", [scope, task])),
              questions: questions
            }
          ]
      end
    end)
  end

  defp memory_choices(%{read_mode: :saved}, _, _, _), do: []

  defp memory_choices(%{memory_enabled: true} = p, scope, grants, claims) do
    for %{artifact: id, value: value} <- claims,
        selectable?(value) and authorized?(p, scope, id, grants, "project"),
        do: id
  end

  defp memory_choices(_, _, _, _), do: []

  # An exact revision check binds an owner correction. Supersede the current
  # memory selection in the same transaction; never copy old claims as facts.
  def correct_task(
        p,
        scope,
        grants,
        task,
        expected,
        %{field: field, value: correction} = request,
        recorded
      )
      when field in ~w(objective activity blocker resource significance disposition) and
             is_binary(correction) and byte_size(correction) in 1..1024 do
    p = Jarvis.Journal.Retention.sample(p, scope)

    Jarvis.Journal.Budget.routine(p, fn ->
      fence!(p, scope)

      validate_correction!(field, correction)

      rev = current_revision!(p.db, scope, task, expected)
      require_visible_revision(p, scope, expected, grants)
      [[number]] = query(p.db, "task_next_revision", [scope, task])
      {support, resource} = owner_support(p, scope, grants, request, recorded)
      originals = Enum.map(support, & &1["original"])

      claim = %{
        "field" => field,
        "value" => correction,
        "basis" => "owner_declared",
        "support" => support
      }

      next =
        derived(
          p.db,
          scope,
          "task.revision",
          "declared",
          recorded,
          recorded,
          %{
            "task" => task,
            "basis" => "owner_declared",
            "changes" => [claim],
            "previous" => expected,
            "revision" => number
          },
          [expected | originals]
        )

      subject = task <> ":" <> field
      query(p.db, "owner_supersede", [scope, subject])
      write(p.db, "owner_correction", [scope, subject, number, next, expected])
      write(p.db, "task_revision_next", [scope, task, number, next])
      query(p.db, "task_resource_copy", [next, scope, expected])
      write(p.db, "task_current_advance", [number, scope, task, rev])

      claim_id =
        derived(
          p.db,
          scope,
          "task.claim",
          "declared",
          recorded,
          recorded,
          Map.put(claim, "revision", next),
          [next | originals]
        )

      if resource, do: query(p.db, "task_resource", [scope, resource, next])
      publish_claim(p.db, scope, task, claim_id, claim, recorded)
      record_disposition(field, correction, claim_id, p, scope, task)

      %{task: task, revision: next}
    end)
  end

  def correct_task(_, _, _, _, _, _, _), do: {:error, :invalid_correction}

  defp current_revision!(db, scope, task, expected) do
    case query(db, "task_selected_revision", [scope, task]) do
      [[rev, ^expected]] -> rev
      _ -> fail(:stale_revision)
    end
  end

  defp validate_correction!(field, value) do
    unless String.valid?(value) and String.trim(value) != "" and
             (field != "disposition" or
                value in ~w(unresolved active waiting interrupted completed abandoned)),
           do: fail(:invalid_correction)
  end

  defp owner_support(_, _, _, request, _) when map_size(request) == 2, do: {[], nil}

  defp owner_support(
         p,
         scope,
         grants,
         %{field: "resource", evidence: %{id: id, part: part, extent: [lo, hi]} = evidence} =
           request,
         recorded
       )
       when map_size(request) == 3 and map_size(evidence) == 3 and is_binary(id) and
              is_binary(part) and is_integer(lo) and is_integer(hi) and lo >= 0 and
              (hi - lo) in 1..2048 do
    with [[_, _, _, _, _, time, _, resource] = row] when is_integer(time) and time <= recorded <-
           query(p.db, "original_info", [scope, id]),
         {_, _} <- descriptor(p, scope, row, grants, "answer"),
         %{bytes: _} <- verified_excerpt(p.db, scope, id, part, [lo, hi]) do
      {[%{"original" => id, "part" => part, "extent" => [lo, hi]}], resource}
    else
      _ -> fail(:denied)
    end
  end

  defp owner_support(_, _, _, _, _), do: fail(:invalid_correction)

  def resume(p, scope, grants, task, cut, until_us)
      when is_binary(task) and cut in 0..9_223_372_036_854_775_807 and
             until_us in -9_223_372_036_854_775_808..9_223_372_036_854_775_807 do
    p = Jarvis.Journal.Retention.sample(p, scope)

    snapshot(p.db, fn ->
      fence!(p, scope)
      [[latest]] = query(p.db, "scope_cut", [scope])
      cut = min(cut, latest)

      resume_at_cut(p, scope, task, cut, until_us, grants)
    end)
  end

  def resume(_, _, _, _, _, _), do: {:error, :invalid_query}

  defp eligible_candidate(lineage, route, p, scope, grants, claim, field) do
    with true <- lineage != [] and length(lineage) <= 64,
         true <-
           Enum.all?(lineage, fn row ->
             match?(
               {_, %{interpret: %{route: ^route}}},
               descriptor(p, scope, row, grants, "interpret")
             )
           end),
         %{bytes: bytes} <- verified_part(p.db, scope, claim, "body"),
         {:ok, %{"field" => ^field, "value" => value} = body} <- JSON.decode(bytes) do
      [
        %{
          field: field,
          artifact: claim,
          value: value,
          support: direct_support(body, lineage),
          retry_original: retry_original(body)
        }
      ]
    else
      _ -> []
    end
  end

  # Authorization follows every dependency. Affiliation requires an
  # original expressly cited by the currently selected claim.
  defp direct_support(%{"support" => support}, lineage) do
    ids = MapSet.new(support, & &1["original"])
    Enum.filter(lineage, &MapSet.member?(ids, Enum.at(&1, 1)))
  end

  defp retry_original(%{
         "field" => "stage",
         "relation" => "retry",
         "support" => [_, _, %{"original" => invocation}]
       }),
       do: invocation

  defp retry_original(_), do: nil

  defp current_lineage?(p, scope, claim, route, grants) do
    case query(p.db, "lineage_originals", [scope, claim, scope, scope]) do
      [] ->
        false

      originals ->
        Enum.all?(originals, fn row ->
          match?(
            {_, %{interpret: %{route: ^route}}},
            descriptor(p, scope, row, grants, "interpret")
          )
        end)
    end
  end

  defp record_task_links(body, db, packet, scope, task, revision) do
    for link <- body["links"] do
      case link do
        %{"kind" => "child", "target_ref" => target} ->
          write(db, "task_parent", [packet.candidates[target].task, scope, task])

        %{"kind" => "resume"} ->
          write(db, "task_focus_update", [scope, task, revision])

        _ ->
          :ok
      end
    end
  end

  defp open_questions(p, scope, task, grants, cut, until_us) do
    rows = query(p.db, "task_question_rows", [scope, task, cut, until_us])

    for [question, status, id, time] <- rows,
        value = visible(p, scope, id, grants),
        not is_nil(value),
        do: %{question: question, status: status, artifact: id, effective_us: time, value: value}
  end

  defp record_disposition(field, correction, claim_id, p, scope, task) do
    if field == "disposition" do
      closure = if correction in ~w(completed abandoned), do: claim_id, else: nil
      write(p.db, "task_owner_status", [correction, closure, scope, task])
    end
  end

  defp resume_at_cut(p, scope, task, cut, until_us, grants) do
    case query(p.db, "task_at_cut", [scope, task, cut, until_us]) do
      [[revision, effective, _]] ->
        if not visible?(p, scope, revision, grants), do: fail(:denied)

        claims =
          visible_claims(
            p,
            scope,
            grants,
            query(p.db, "task_claims_at_cut", [scope, task, cut, until_us])
          )

        questions = open_questions(p, scope, task, grants, cut, until_us)

        originals =
          [revision | Enum.map(claims ++ questions, & &1.artifact)]
          |> Enum.flat_map(&query(p.db, "lineage_originals", [scope, &1, scope, scope]))
          |> Enum.uniq_by(&Enum.at(&1, 1))
          |> Enum.map(&resume_original(&1, cut, until_us))
          |> Enum.sort_by(&{&1.occurred_us, &1.ordinal}, :desc)

        by_id = Map.new(originals, &{&1.id, &1})
        claims = Enum.map(claims, &with_excerpts(&1, p.db, scope, by_id))

        %{
          task: task,
          revision: revision,
          cut: cut,
          effective_us: effective,
          until_us: until_us,
          claims: claims,
          guidance: guidance(claims, originals),
          questions: questions,
          originals: Enum.take(originals, 32),
          more_originals: length(originals) > 32,
          basis: "Dated evidence and owner declarations"
        }

      _ ->
        fail(:not_found)
    end
  end

  defp guidance(claims, originals) do
    selected = Map.new(claims, &{&1.field, &1})

    case selected["disposition"] do
      %{value: %{"value" => status}} when status in ~w(completed abandoned) -> :closed
      %{value: %{"value" => "waiting"}} -> :waiting
      _ -> activity_guidance(selected["activity"], selected["resource"], originals)
    end
  end

  defp activity_guidance(
         %{value: %{"relation" => "queued"}, excerpts: [_, %{id: id}]},
         _resource,
         [%{id: id} | _]
       ),
       do: :check_queue

  defp activity_guidance(
         _activity,
         %{value: %{"basis" => "owner_declared"}, excerpts: [%{id: id}]},
         [%{id: id} | _]
       ),
       do: :review_resource

  defp activity_guidance(_, _, _), do: :insufficient

  defp with_excerpts(claim, db, scope, originals) do
    excerpts =
      Enum.map(Map.get(claim.value, "support", []), fn support ->
        %{"original" => id, "part" => part, "extent" => extent} = support

        with %{kind: kind, occurred_us: time, resource: resource} <- originals[id],
             %{bytes: bytes, fidelity: fidelity, full_bytes: full_bytes} <-
               verified_excerpt(db, scope, id, part, extent) do
          %{
            id: id,
            kind: kind,
            occurred_us: time,
            part: part,
            resource: resource,
            full_bytes: full_bytes,
            extent: extent,
            fidelity: fidelity,
            bytes: :binary.copy(bytes)
          }
        else
          _ -> fail(:integrity)
        end
      end)

    Map.put(claim, :excerpts, excerpts)
  end

  defp selected_claims(selected, p, scope, route, grants) do
    Enum.flat_map(selected, fn [field, claim] ->
      if field in ~w(objective activity blocker stage resource) do
        lineage = query(p.db, "lineage_originals", [scope, claim, scope, scope])

        eligible_candidate(lineage, route, p, scope, grants, claim, field)
      else
        []
      end
    end)
  end

  defp record_questions(body, task, db, scope, occurred, recorded, result_id) do
    for question <- body["questions"] do
      identity =
        digest([
          task,
          String.downcase(String.trim(question["text"])),
          String.downcase(String.trim(question["missing_fact"]))
        ])

      artifact =
        derived(db, scope, "task.question", "inferred", occurred, recorded, question, [
          result_id
        ])

      query(db, "task_question_create", [scope, task, identity, artifact])
    end
  end

  defp visible_claims(p, scope, grants, rows) do
    Enum.flat_map(rows, fn [field, id] ->
      case visible(p, scope, id, grants) do
        nil -> []
        value -> [%{field: field, artifact: id, value: value}]
      end
    end)
  end

  defp require_visible_revision(p, scope, expected, grants) do
    unless visible?(p, scope, expected, grants), do: fail(:denied)
  end

  defp advance_task(candidate, db, number, scope, task) do
    if candidate,
      do: write(db, "task_current_advance", [number, scope, task, candidate.current_revision])
  end

  defp record_claims(db, scope, {task, revision}, body, packet, result_id, {occurred, recorded}) do
    for claim <- body["changes"] do
      evidence = Enum.map(claim["refs"], &packet.refs[&1])

      support =
        Enum.map(evidence, fn e ->
          %{"original" => e.id, "part" => e.key, "extent" => e.extent}
        end)

      claim = Map.merge(claim, %{"support" => support, "revision" => revision})

      artifact =
        derived(
          db,
          scope,
          "task.claim",
          "inferred",
          occurred,
          recorded,
          claim,
          [result_id | Enum.map(evidence, & &1.id)]
        )

      publish_claim(db, scope, task, artifact, claim, occurred)
    end
  end

  defp publish_claim(db, scope, task, artifact, claim, occurred) do
    field = claim["field"]

    for %{"original" => id, "part" => part, "extent" => [lo, hi]} <- claim["support"] do
      write(db, "support_edge", [scope, artifact, field, id, part, lo, hi])
    end

    write(db, "task_claim_event", [scope, task, field, artifact])
    if is_integer(occurred), do: write(db, "task_claim_refresh", [scope, task, field])
    withdraw_changed_selection(db, scope, task, field)
  end

  # All inputs have already passed visibility checks in this snapshot. An
  # interpretation involving later or undated inputs cannot establish a dated fact.
  defp resume_original([ord, id, kind, _, _, time, _, resource], cut, until_us)
       when ord <= cut and is_integer(time) and time <= until_us,
       do: %{id: id, kind: kind, occurred_us: time, ordinal: ord, resource: resource}

  defp resume_original(_, _, _), do: fail(:unresolved_chronology)
end
