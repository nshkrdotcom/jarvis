defmodule Jarvis.Journal.Query do
  @moduledoc "Bounded authorized views, lexical and attributable semantic retrieval."
  import Jarvis.Journal.SQL
  import Jarvis.Journal.Evidence
  alias Jarvis.{Journal, Core.EvidencePassage, Core.TimelineCursor}
  alias Jarvis.Journal.Tasks

  def current(p, scope, grants) do
    p = Jarvis.Journal.Retention.sample(p, scope)

    snapshot(p.db, fn ->
      fence!(p, scope)

      streams = Journal.streams(p)

      allowed =
        streams
        |> Map.values()
        |> Enum.filter(fn x ->
          elem(x.stream, 0) == scope and stream_allowed?(x, grants[x.stream], "owner_display")
        end)

      if allowed == [], do: fail(:denied)
      sources = MapSet.new(allowed, &{elem(&1.stream, 1), elem(&1.stream, 2)})

      coverage =
        Enum.filter(query(p.db, "scope_frontiers", [scope]), fn [source, stream | _] ->
          MapSet.member?(sources, {source, stream})
        end)

      gaps =
        Enum.filter(query(p.db, "scope_gaps", [scope]), fn [source, stream | _] ->
          MapSet.member?(sources, {source, stream})
        end)

      in_scope = Enum.count(streams, fn {{s, _, _}, _} -> s == scope end)

      working_head(p, scope, grants)
      |> Map.merge(%{frontiers: coverage, gaps: gaps, tasks: Tasks.list(p, scope, grants)})
      |> Map.merge(
        aggregates(p, scope, length(allowed) == in_scope, in_scope == map_size(streams))
      )
    end)
  end

  defp aggregates(p, scope, true, whole_profile) do
    [[collecting]] = query(p.db, "demand_count", [scope])

    %{
      units: query(p.db, "unit_counts", [scope]),
      collecting: collecting,
      budget: if(whole_profile, do: Journal.Budget.usage(p)),
      retention: Journal.Retention.status(p, scope),
      memory: query(p.db, "memory_counts", [scope]),
      aggregate_coverage: :scope
    }
  end

  defp aggregates(_, _, false, _) do
    %{
      units: [],
      collecting: nil,
      budget: nil,
      retention: [],
      memory: [],
      aggregate_coverage: :restricted
    }
  end

  # Exact lexical and locally resolved semantic discovery. Remote summaries
  # are not evidence and never reach the owner result.
  def answer(p, scope, grants, question, options \\ %{})

  def answer(p, scope, grants, question, options)
      when is_binary(question) and byte_size(question) in 1..1024 do
    p = Jarvis.Journal.Retention.sample(p, scope)

    snapshot(p.db, fn ->
      fence!(p, scope)
      unless String.valid?(question), do: fail(:invalid_question)
      terms = EvidencePassage.terms(question)
      [[latest]] = query(p.db, "scope_cut", [scope])
      cut = min(latest, Map.get(options, :cut, latest))
      {entries, coverage} = lexical_entries(p, scope, grants, terms, cut)

      semantic = semantic_entries(p, scope, grants, cut, terms, Map.get(options, :semantic, []))
      entries = Enum.uniq_by(entries ++ semantic, &{&1.id, &1.part, &1.extent}) |> Enum.take(12)

      %{
        status: if(entries == [], do: :insufficient_evidence, else: :evidence_only),
        cut: cut,
        entries: entries,
        lexical_coverage: coverage,
        memory: Map.get(options, :memory, :not_requested),
        memory_coverage: Map.get(options, :memory_coverage),
        basis:
          "authorized original extents; semantic candidates resolved locally; not an inferred answer"
      }
    end)
  end

  def answer(_, _, _, _, _), do: {:error, :invalid_question}

  # Only an explicitly requested synthesis uses the enrolled local route.
  # Answer/display grants alone do not authorize model disclosure.
  def synthesis_packet(p, scope, grants, question, answer) do
    p = Jarvis.Journal.Retention.sample(p, scope)

    snapshot(p.db, fn ->
      fence!(p, scope)

      selected =
        Enum.flat_map(answer.entries, fn e ->
          synthesis_entry(p, scope, grants, answer, e)
        end)

      build_answer_packet(selected, question, answer)
    end)
  end

  def synthesize(p, scope, grants, question, permit, capacity) do
    with {:ok, answer} <- answer(p, scope, grants, question) do
      synthesize_packet(p, scope, grants, question, answer, permit, capacity)
    end
  end

  defp refreshed_answer(p, scope, grants, question, permit, status) do
    with true <- permit.(),
         {:ok, answer} <- answer(p, scope, grants, question),
         true <- permit.() do
      {:ok, Map.put(answer, :synthesis, status)}
    else
      _ -> {:error, :denied}
    end
  end

  defp question_provider(p, scope, op, fp, permit, capacity, :issued) do
    with true <- permit.(), :ok <- capacity.(:issued) do
      case issue_question(p, scope, op, fp) do
        {:ok, :ok} ->
          confirm_provider_issue(permit, p, scope, op, fp, capacity)

        _ ->
          capacity.(:returned)
          {:error, :issue_unavailable}
      end
    else
      _ -> {:error, :denied}
    end
  end

  defp question_provider(p, _scope, op, fp, _permit, capacity, :returned) do
    case transaction(p.db, fn -> write(p.db, "model_return", [op, fp]) end) do
      {:ok, :ok} -> capacity.(:returned)
      _ -> {:error, :settlement_unavailable}
    end
  end

  defp question_provider(_, _, _, _, _, capacity, :uncertain), do: capacity.(:uncertain)

  defp semantic_entries(p, scope, grants, cut, terms, groups) do
    Enum.flat_map(Enum.take(groups, 32), fn
      {generation, documents} when is_list(documents) and length(documents) in 1..16 ->
        selected =
          Enum.map(Enum.uniq(documents), fn doc ->
            semantic_candidate(p, scope, generation, doc, cut, grants)
          end)

        # Reject the complete group if any attribution has disappeared.
        rank_semantic_entries(selected, p, scope, cut, grants, terms)

      _ ->
        []
    end)
    |> Enum.take(8)
  end

  def timeline(p, scope, grants, %{from_us: from, until_us: until, cursor: cursor, actor: actor})
      when is_integer(from) and is_integer(until) and from < until and is_binary(actor) and
             byte_size(actor) == 64 do
    p = Journal.Retention.sample(p, scope)
    snapshot(p.db, fn -> read_timeline(p, scope, actor, from, until, cursor, grants) end)
  end

  def timeline(_, _, _, _), do: {:error, :invalid_cursor}

  defp working_head(p, scope, grants) do
    case query(p.db, "working_head", [scope]) do
      [[measured, interpreted, mt, it, rev]] ->
        measurement = visible(p, scope, measured, grants)
        interpretation = visible(p, scope, interpreted, grants)

        %{
          measured: measurement,
          interpreted: interpretation,
          measured_through: if(measurement, do: mt, else: 0),
          interpreted_through: if(interpretation, do: it, else: 0),
          revision: rev
        }

      _ ->
        %{
          measured: nil,
          interpreted: nil,
          measured_through: 0,
          interpreted_through: 0,
          revision: 0
        }
    end
  end

  defp lexical_entries(_, _, _, [], _), do: {[], :no_terms}

  defp lexical_entries(p, scope, grants, terms, cut) do
    lanes =
      for {{^scope, source, _} = stream, d} <- Journal.streams(p),
          stream_allowed?(d, grants[stream], "answer"),
          do: [source, d.representation]

    expression = Enum.map_join(terms, " OR ", &~s("#{&1}"))

    clock =
      case p.retention_sample do
        {:ok, utc} -> utc
        _ -> nil
      end

    rows = query(p.db, "answer_candidates", [expression, scope, cut, JSON.encode!(lanes), clock])

    matches =
      rows
      |> Stream.take(64)
      |> matching_entries(p, scope, grants, terms)
      |> Enum.take(9)

    coverage =
      cond do
        match?({:error, _}, p.retention_sample) -> :clock_uncertain
        length(rows) > 64 or length(matches) > 8 -> :limited
        true -> :within_budget
      end

    {Enum.take(matches, 8), coverage}
  end

  defp matching_entries(rows, p, scope, grants, terms) do
    Stream.flat_map(rows, fn row ->
      [ord, original, kind, _, _, time, _, _, key] = row

      with {_, %{answer: true, owner_display: true}} <-
             descriptor(p, scope, Enum.take(row, 8), grants, "answer"),
           %{fidelity: fidelity, bytes: bytes, source_extent: source_extent} <-
             verified_part(p.db, scope, original, key),
           true <- fidelity in ["source_text", "structured"],
           %{bytes: excerpt, extent: extent, complete: complete} <-
             EvidencePassage.matching(bytes, terms, 2048) do
        [
          %{
            id: original,
            ord: ord,
            kind: kind,
            occurred_us: time,
            part: key,
            extent: extent,
            source_extent: source_extent,
            bytes: excerpt,
            fidelity: fidelity,
            complete: complete,
            discovery: :lexical
          }
        ]
      else
        _ -> []
      end
    end)
  end

  defp ensure_packet_budget(model) do
    if byte_size(JSON.encode!(model)) > 24_000, do: fail(:capacity)
  end

  defp synthesize_packet(p, scope, grants, question, answer, permit, capacity) do
    case synthesis_packet(p, scope, grants, question, answer) do
      {:ok, packet} ->
        if permit.() and capacity.(:acquire) == :ok do
          try do
            operation = id()
            fingerprint = route_fingerprint(packet.route)

            observe = fn phase ->
              question_provider(p, scope, operation, fingerprint, permit, capacity, phase)
            end

            result = Jarvis.Cognition.synthesize(packet.route, packet, permit, observe)

            with {:ok, proposed} <- result,
                 true <- permit.(),
                 {:ok, ^answer} <- answer(p, scope, grants, question, %{cut: answer.cut}),
                 {:ok, ^packet} <- synthesis_packet(p, scope, grants, question, answer),
                 true <- permit.() do
              claims =
                for c <- proposed["claims"],
                    do: %{
                      basis: c["basis"],
                      text: c["text"],
                      citations:
                        Enum.map(c["refs"], fn ref ->
                          Map.take(packet.refs[ref], [
                            :id,
                            :part,
                            :extent,
                            :source_extent,
                            :fidelity
                          ])
                        end)
                    }

              {:ok,
               Map.merge(answer, %{
                 status: :synthesized,
                 claims: claims,
                 unresolved: proposed["unresolved"],
                 basis:
                   "exact quotations and model hypotheses; not independently verified conclusions"
               })}
            else
              _ -> refreshed_answer(p, scope, grants, question, permit, :unavailable)
            end
          after
            capacity.(:release)
          end
        else
          refreshed_answer(p, scope, grants, question, permit, :busy)
        end

      _ ->
        refreshed_answer(p, scope, grants, question, permit, :no_eligible_route)
    end
  end

  defp confirm_provider_issue(permit, p, scope, op, fp, capacity) do
    if permit.(),
      do: :ok,
      else:
        (
          question_provider(p, scope, op, fp, permit, capacity, :returned)
          {:error, :denied}
        )
  end

  defp rank_semantic_entries(selected, p, scope, cut, grants, terms) do
    if Enum.any?(selected, &is_nil/1) do
      []
    else
      selected
      |> Enum.flat_map(fn selection ->
        query(p.db, "selection_support", [scope, selection])
      end)
      |> Enum.uniq()
      |> Enum.take(8)
      |> Enum.flat_map(&semantic_entry(p, scope, grants, cut, terms, &1))
    end
  end

  defp read_timeline(p, scope, actor, from, until, cursor, grants) do
    fence!(p, scope)
    [[cut]] = query(p.db, "scope_cut", [scope])

    binding = [
      p.store,
      p.gate_epoch,
      scope,
      scope_descriptor!(p, scope).scope_epoch,
      p.revision,
      to_string(Map.get(p, :read_mode, :armed)),
      actor,
      from,
      until
    ]

    now = System.monotonic_time(:millisecond)

    {cut, t, key} =
      case cursor do
        nil ->
          {cut, until, ""}

        token ->
          case TimelineCursor.verify(p.secret, binding, token, now) do
            {:ok, {previous, t, key}} when previous <= cut and t >= from and t < until ->
              {previous, t, key}

            _ ->
              fail(:invalid_cursor)
          end
      end

    rows = query(p.db, "timeline", [scope, cut, from, until, t, t, key])

    shown =
      rows
      |> Enum.take(64)
      |> Enum.flat_map(fn [ord, id, kind, origin, _, _, time, recorded, resource] ->
        if visible?(p, scope, id, grants),
          do: [
            %{
              ord: ord,
              id: id,
              kind: kind,
              origin: origin,
              occurred_us: time,
              recorded_us: recorded,
              resource: resource
            }
          ],
          else: []
      end)

    next =
      if length(rows) > 64 do
        [_, id, _, _, _, _, time | _] = Enum.at(rows, 63)
        TimelineCursor.issue(p.secret, binding, {cut, time, id}, now)
      end

    %{cut: cut, entries: shown, next: next, omitted: min(length(rows), 64) - length(shown)}
  end

  defp model_evidence(refs) do
    for {ref, e} <- Enum.sort(refs),
        do: %{
          "ref" => ref,
          "kind" => e.kind,
          "fidelity" => e.fidelity,
          "role" => "source_data",
          "text" => e.bytes,
          "occurred_us" => e.occurred_us
        }
  end

  defp issue_question(p, scope, op, fp) do
    Jarvis.Journal.Budget.routine(p, fn ->
      fence!(p, scope)
      write(p.db, "model_issue", [op, fp, System.system_time(:microsecond)])
    end)
  end

  defp semantic_candidate(p, scope, generation, doc, cut, grants) do
    case query(p.db, "memory_candidate", [scope, generation, doc, cut]) do
      [[id]] ->
        if authorized?(p, scope, id, grants, "answer") and
             authorized?(p, scope, id, grants, "project"),
           do: id

      _ ->
        nil
    end
  end

  defp build_answer_packet(selected, question, answer) do
    case selected do
      [{route, _} | _] ->
        rows = for {r, e} <- selected, r == route, do: e

        refs =
          rows |> Enum.take(8) |> Enum.with_index(1) |> Map.new(fn {e, n} -> {"e#{n}", e} end)

        evidence =
          model_evidence(refs)

        model = %{
          "schema" => 1,
          "purpose" => "answer",
          "question" => question,
          "cut" => answer.cut,
          "evidence" => evidence,
          "omitted" => length(answer.entries) - map_size(refs)
        }

        ensure_packet_budget(model)
        %{route: route, model: model, refs: refs}

      [] ->
        fail(:no_eligible_route)
    end
  end

  defp synthesis_entry(p, scope, grants, answer, e) do
    with [[ord, _, _, _, _, _, _, _] = row] <- query(p.db, "original_info", [scope, e.id]),
         true <- ord <= answer.cut,
         {_, _} <- descriptor(p, scope, row, grants, "answer"),
         {_, %{interpret: %{route: route}}} <-
           descriptor(p, scope, row, grants, "interpret"),
         %{bytes: bytes, fidelity: fidelity} <- verified_part(p.db, scope, e.id, e.part),
         [lo, hi] <- e.extent,
         true <- lo >= 0 and hi > lo and hi <= byte_size(bytes),
         true <- e.bytes == binary_part(bytes, lo, hi - lo) and fidelity == e.fidelity do
      [{route, e}]
    else
      _ -> []
    end
  end

  defp semantic_entry(p, scope, grants, cut, terms, [id, part, lo, hi]) do
    with [[ord, ^id, kind, _, _, time, _, _] = row] <-
           query(p.db, "original_info", [scope, id]),
         true <- ord <= cut,
         {_, _} <- descriptor(p, scope, row, grants, "answer"),
         %{bytes: bytes, fidelity: fidelity, source_extent: source_extent} <-
           verified_part(p.db, scope, id, part),
         true <- fidelity in ["source_text", "structured"],
         true <- lo >= 0 and hi > lo and hi <= byte_size(bytes),
         original = binary_part(bytes, lo, hi - lo),
         %{bytes: excerpt, extent: [a, b]} <-
           EvidencePassage.matching(original, terms, 2048) ||
             EvidencePassage.prefix(original, 2048) do
      [
        %{
          id: id,
          ord: ord,
          kind: kind,
          occurred_us: time,
          part: part,
          extent: [lo + a, lo + b],
          bytes: excerpt,
          fidelity: fidelity,
          source_extent: source_extent,
          complete: lo + a == 0 and lo + b == byte_size(bytes),
          discovery: :semantic_candidate
        }
      ]
    else
      _ -> []
    end
  end
end
