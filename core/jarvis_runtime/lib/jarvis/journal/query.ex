defmodule Jarvis.Journal.Query do
  @moduledoc "Bounded authorized views, lexical retrieval and explicit synthesis."
  import Jarvis.Journal.SQL
  import Jarvis.Journal.Evidence
  alias Jarvis.{Journal, Core.EvidencePassage, Core.TimelineCursor}
  alias Jarvis.Journal.Tasks

  def current(p, scope, grants) do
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
      |> Map.merge(%{
        frontiers: coverage,
        gaps: gaps,
        tasks: Tasks.list(p, scope, grants),
        editable: p[:read_mode] != :saved,
        search: search_availability(p, scope, grants)
      })
      |> Map.merge(
        aggregates(p, scope, length(allowed) == in_scope, in_scope == map_size(streams))
      )
    end)
  end

  @doc "Content-free counts of currently authorized permanent originals and recorded gaps."
  def collection(p, scope, grants) do
    snapshot(p.db, fn ->
      fence!(p, scope)
      now = System.system_time(:microsecond)

      originals =
        Map.new(query(p.db, "collection_originals", [now - 900_000_000, scope]), fn
          [source, stream, total, recent, recorded, occurred, bytes] ->
            {{source, stream},
             %{
               total: total,
               recent: recent,
               last_recorded_us: recorded,
               last_occurred_us: occurred,
               bytes: bytes
             }}
        end)

      gaps =
        Enum.group_by(query(p.db, "collection_gaps", [scope]), fn [source, stream | _] ->
          {source, stream}
        end)

      for {{s, source, stream} = key, d} <- Journal.streams(p),
          s == scope and stream_allowed?(d, grants[key], "owner_display"),
          into: %{} do
        Journal.assert_read_stream!(d)

        counts =
          Map.get(originals, {source, stream}, %{
            total: 0,
            recent: 0,
            last_recorded_us: nil,
            last_occurred_us: nil,
            bytes: 0
          })

        reasons =
          Map.new(Map.get(gaps, {source, stream}, []), fn [_, _, reason, n] -> {reason, n} end)

        {key, Map.put(counts, :gaps, reasons)}
      end
    end)
  end

  defp aggregates(p, scope, true, whole_profile) do
    [[collecting]] = query(p.db, "demand_count", [scope])

    %{
      units:
        Map.new(query(p.db, "unit_counts", [scope]), fn [state, groups, observations, failed] ->
          {state, %{groups: groups, observations: observations, failed: failed}}
        end),
      collecting: collecting,
      budget: if(whole_profile, do: Journal.Budget.usage(p)),
      retention: Journal.Retention.status(p, scope),
      aggregate_coverage: :scope
    }
  end

  defp aggregates(_, _, false, _) do
    %{
      units: %{},
      collecting: nil,
      budget: nil,
      retention: [],
      aggregate_coverage: :restricted
    }
  end

  # Local authorized lexical evidence, never inferred facts.
  def answer(p, scope, grants, question), do: answer_at(p, scope, grants, question, nil)

  defp answer_at(p, scope, grants, question, requested_cut)
       when is_binary(question) and byte_size(question) in 1..1024 do
    snapshot(p.db, fn ->
      fence!(p, scope)
      unless String.valid?(question), do: fail(:invalid_question)
      lanes = search_lanes(p, scope, grants)
      if lanes == [], do: fail(:search_unavailable)
      terms = EvidencePassage.terms(question)
      [[latest]] = query(p.db, "scope_cut", [scope])
      cut = if is_nil(requested_cut), do: latest, else: min(latest, requested_cut)
      {entries, coverage} = lexical_entries(p, scope, grants, lanes, terms, cut)

      %{
        status: if(entries == [], do: :insufficient_evidence, else: :evidence_only),
        cut: cut,
        entries: entries,
        lexical_coverage: coverage,
        basis: "authorized original extents; local text search; not an inferred answer"
      }
    end)
  end

  defp answer_at(_, _, _, _, _), do: {:error, :invalid_question}

  # Only an explicitly requested synthesis uses the enrolled local route.
  # Answer/display grants alone do not authorize model disclosure.
  def synthesis_packet(p, scope, grants, question, answer) do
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

  def timeline(
        p,
        scope,
        grants,
        %{from_us: from, until_us: until, cursor: cursor, actor: actor} = request
      )
      when is_integer(from) and is_integer(until) and from < until and is_binary(actor) and
             byte_size(actor) == 64 do
    kind = Map.get(request, :kind, "all")

    if kind in ~w(all filesystem.events process.events) do
      snapshot(p.db, fn -> read_timeline(p, scope, actor, from, until, cursor, grants, kind) end)
    else
      {:error, :invalid_cursor}
    end
  end

  def timeline(_, _, _, _), do: {:error, :invalid_cursor}

  # Deterministic current work is a read of canonical retained originals. It
  # does not require a job, cursor, episode, or copy of the observation.
  defp working_head(p, scope, grants) do
    row =
      Journal.streams(p)
      |> Enum.flat_map(fn {{s, source, _} = key, d} ->
        if s == scope and stream_allowed?(d, grants[key], "extract") and
             stream_allowed?(d, grants[key], "owner_display") do
          Journal.assert_read_stream!(d)

          case query(p.db, "latest_measurement", [scope, source, d.representation]) do
            [[_, _, _, _, _, _, _, resource] = row] ->
              if Jarvis.Core.SourceItem.resource_allowed?(d.representation, d.locator, resource),
                do: [row],
                else: fail(:integrity)

            [] ->
              []
          end
        else
          []
        end
      end)
      |> Enum.max_by(&hd/1, fn -> nil end)

    {measurement, mt} =
      case row do
        [ord, id | _] ->
          with %{bytes: bytes} <- verified_part(p.db, scope, id, "fields"),
               {:ok, fields} when is_map(fields) <- JSON.decode(bytes) do
            {Jarvis.Core.WorkingContext.measured(row, fields), ord}
          else
            _ -> fail(:integrity)
          end

        nil ->
          {nil, 0}
      end

    {interpretation, it, revision} =
      case query(p.db, "working_head", [scope]) do
        [[_, interpreted, _, it, rev]] when it <= mt ->
          result = visible(p, scope, interpreted, grants)
          {result, if(result, do: it, else: 0), rev}

        _ ->
          {nil, 0, 0}
      end

    %{
      measured: measurement,
      interpreted: interpretation,
      measured_through: mt,
      interpreted_through: it,
      revision: max(mt, revision)
    }
  end

  defp search_lanes(p, scope, grants) do
    for {{^scope, _, _} = stream, d} <- Journal.streams(p),
        stream_allowed?(d, grants[stream], "search") do
      Journal.assert_read_stream!(d)
      {stream, d}
    end
  end

  defp search_availability(p, scope, grants) do
    lanes = search_lanes(p, scope, grants)

    %{
      lanes: Enum.sort(Enum.map(lanes, &elem(&1, 0))),
      synthesis:
        lanes
        |> Enum.filter(fn {key, d} -> interpretation_route?(d, grants[key]) end)
        |> Enum.map(&elem(&1, 0))
        |> Enum.sort()
    }
  end

  defp lexical_entries(_, _, _, _, [], _), do: {[], :no_terms}

  defp lexical_entries(p, scope, grants, eligible, terms, cut) do
    lanes = for {{_, source, _}, d} <- eligible, do: [source, d.representation]

    expression = Enum.map_join(terms, " OR ", &~s("#{&1}"))

    rows = query(p.db, "answer_candidates", [expression, scope, cut, JSON.encode!(lanes)])

    matches =
      rows
      |> Stream.take(64)
      |> matching_entries(p, scope, grants, terms)
      |> Enum.take(9)

    coverage =
      cond do
        length(rows) > 64 or length(matches) > 8 -> :limited
        true -> :within_budget
      end

    {Enum.take(matches, 8), coverage}
  end

  defp matching_entries(rows, p, scope, grants, terms) do
    Stream.flat_map(rows, fn row ->
      [ord, original, kind, _, _, time, _, _, key] = row

      with {_, %{answer: true, owner_display: true}} <-
             descriptor(p, scope, Enum.take(row, 8), grants, "search"),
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
            observe =
              Jarvis.ModelExecution.transient(
                p,
                scope,
                route_fingerprint(packet.route),
                permit,
                capacity
              )

            result = Jarvis.Cognition.synthesize(packet.route, packet, permit, observe)

            with {:ok, proposed} <- result,
                 true <- permit.(),
                 {:ok, ^answer} <- answer_at(p, scope, grants, question, answer.cut),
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

  defp read_timeline(p, scope, actor, from, until, cursor, grants, filter) do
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
      until,
      filter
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

    rows = query(p.db, "timeline", [scope, cut, from, until, t, t, key, filter, filter])

    shown =
      rows
      |> Enum.take(64)
      |> Enum.flat_map(fn [ord, id, kind, origin, source, _, time, recorded, resource] ->
        if visible?(p, scope, id, grants) do
          row = %{
            ord: ord,
            id: id,
            kind: kind,
            origin: origin,
            source: source,
            occurred_us: time,
            recorded_us: recorded,
            resource: resource
          }

          case kind do
            "process.events" ->
              [
                Map.put(
                  row,
                  :process,
                  Journal.ProcessObservation.describe(
                    p,
                    scope,
                    grants,
                    id,
                    source,
                    resource,
                    time,
                    cut
                  )
                )
              ]

            "filesystem.events" ->
              with %{bytes: bytes} <- verified_part(p.db, scope, id, "fields"),
                   {:ok, %{"operation" => operation, "path" => path}}
                   when is_binary(operation) and is_binary(path) <- JSON.decode(bytes) do
                [Map.put(row, :filesystem, %{operation: operation, path: path})]
              else
                _ -> [row]
              end

            _ ->
              [row]
          end
        else
          []
        end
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
         {d, %{interpret: %{route: route}} = grant} <-
           descriptor(p, scope, row, grants, "search"),
         true <- interpretation_route?(d, grant),
         %{bytes: bytes, fidelity: fidelity} <-
           verified_excerpt(p.db, scope, e.id, e.part, e.extent),
         true <- e.bytes == bytes and fidelity == e.fidelity do
      [{route, e}]
    else
      _ -> []
    end
  end
end
