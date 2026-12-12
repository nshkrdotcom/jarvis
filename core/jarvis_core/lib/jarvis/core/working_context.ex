defmodule Jarvis.Core.WorkingContext do
  @moduledoc "Deterministic measured context and bounded, attributable model packets."
  @window_us 300_000_000
  @max_members 8
  @max_bytes 24_000

  def interval(t) when is_integer(t),
    do: {max(0, t - @window_us), min(9_223_372_036_854_775_807, t + @window_us + 1)}

  def interval(_), do: nil

  def measured([ord, id, kind, source, representation, occurred, recorded, resource], fields) do
    %{
      "original" => id,
      "ord" => ord,
      "kind" => kind,
      "source" => source,
      "representation" => representation,
      "occurred_us" => occurred,
      "recorded_us" => recorded,
      "resource" => resource,
      "fields" => fields,
      "basis" => "measured",
      "completion" => "unknown"
    }
  end

  # Walk consecutive observations, stopping at the first unproven boundary.
  # Cross-source association is deliberately not inferred by proximity alone.
  def segment(primary, candidates, gap?) do
    [ord, id, _, source, rep, time, _, resource] = primary

    same =
      candidates
      |> Enum.filter(fn
        [o, i, _, ^source, ^rep, t, _, ^resource] -> i != id and o < ord and is_integer(t)
        _ -> false
      end)

    {older, later} = Enum.split_with(same, &(Enum.at(&1, 5) <= time))

    {before, before_gap} =
      walk(primary, Enum.sort_by(older, &{Enum.at(&1, 5), hd(&1)}, :desc), gap?, :before)

    {afterwards, after_gap} =
      walk(primary, Enum.sort_by(later, &{Enum.at(&1, 5), hd(&1)}), gap?, :after)

    {Enum.reverse(before) ++ [primary] ++ afterwards, before_gap or after_gap}
  end

  defp walk(primary, rows, gap?, direction) do
    Enum.reduce_while(rows, {primary, [], false}, fn row, {adjacent, acc, _} ->
      {older, newer} = if direction == :before, do: {row, adjacent}, else: {adjacent, row}

      if Enum.at(newer, 5) - Enum.at(older, 5) > @window_us or gap?.(older, newer),
        do: {:halt, {adjacent, acc, true}},
        else: {:cont, {row, [row | acc], false}}
    end)
    |> then(fn {_, rows, boundary} -> {Enum.reverse(rows), boundary} end)
  end

  # Group only consecutive observations with the same source/resource and
  # extraction/interpretation policy. The first trigger bounds the window.
  # This is a bounded scan group, not a guarantee about future arrivals.
  def groups(rows, compatible?) do
    Enum.reduce(rows, [], fn row, groups ->
      case groups do
        [[_ | _] = group | rest] ->
          extend_group(group, row, compatible?, rest, groups)

        [] ->
          [[row]]
      end
    end)
    |> Enum.reverse()
    |> Enum.map(&Enum.reverse/1)
  end

  # Arrival time bounds coalescing independently of discovery scan boundaries.
  # Effective-time ordering is still required for a supported association.
  def demand_group(rows, compatible?) do
    case rows do
      [] ->
        []

      [first | _] ->
        rows
        |> Enum.take_while(fn row ->
          is_integer(Enum.at(row, 6)) and Enum.at(row, 6) >= Enum.at(first, 6) and
            Enum.at(row, 6) - Enum.at(first, 6) <= 2_000_000
        end)
        |> groups(compatible?)
        |> List.first() || [first]
    end
  end

  def seal_demand?(group, available, caught_up, now) do
    case group do
      [] ->
        false

      [first | _] ->
        arrival = Enum.at(first, 6)

        length(group) >= @max_members or length(group) < length(available) or
          (caught_up and (not is_integer(arrival) or now >= arrival + 2_000_000 or now < arrival))
    end
  end

  def features(rows) do
    # These are measurements, not claims of task affiliation or completion.
    events =
      for [ord, id, kind, _, _, time, _, _] <- rows,
          do: %{"original" => id, "ord" => ord, "kind" => kind, "occurred_us" => time}

    transitions =
      rows
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.flat_map(fn
        [
          [_, a, "editor.change", s, rep, t, _, resource],
          [_, b, "editor.change", s, rep, u, _, resource]
        ]
        when is_integer(t) and is_integer(u) and u >= t ->
          [%{"kind" => "observed_editor_revisions", "originals" => [a, b], "elapsed_us" => u - t}]

        _ ->
          []
      end)

    %{"events" => events, "transitions" => transitions, "observations" => length(rows)}
  end

  # A gap prevents asserting a continuous episode. Unknown times cannot join.
  # The primary is always represented, even when the adjacent set is clipped.
  def episode(primary, candidates, gap?) do
    [ord, id, _, _, _, time, _, resource] = primary
    candidates = if gap? or is_nil(time), do: [primary], else: candidates

    members =
      [primary | candidates]
      |> Enum.uniq_by(&Enum.at(&1, 1))
      |> Enum.filter(fn row -> Enum.at(row, 7) == resource and hd(row) <= ord end)

    omitted = max(0, length(members) - @max_members)
    # Keep the primary even if late evidence has many later neighbors.
    members =
      [
        primary
        | members
          |> Enum.reject(&(Enum.at(&1, 1) == id))
          |> Enum.sort_by(&{abs((Enum.at(&1, 5) || 0) - (time || 0)), -hd(&1)})
          |> Enum.take(@max_members - 1)
      ]
      |> Enum.sort_by(&{Enum.at(&1, 5), hd(&1)})

    times = Enum.map(members, &Enum.at(&1, 5))
    interval = if Enum.all?(times, &is_integer/1), do: [Enum.min(times), Enum.max(times) + 1]

    %{
      "primary" => id,
      "resource" => resource,
      "interval" => interval,
      "members" => Enum.map(members, &Enum.at(&1, 1)),
      "policy" => "source-resource-segment-v2",
      "coverage" => episode_coverage(gap?, omitted, interval),
      "omitted" => omitted
    }
  end

  # Each entry is one exact byte extent of one original. Do not send metadata
  # that the source has not authorized for interpretation. No derived prose is
  # used as an original; evidence text is explicitly quoted as data.
  def packet(manifest, entries) do
    {evidence, _} =
      Enum.reduce(Enum.take(entries, @max_members), {[], 0}, fn entry, {acc, used} ->
        bytes = entry.bytes

        if is_binary(bytes) and byte_size(bytes) > 0 and byte_size(bytes) <= 8_192 and
             String.valid?(bytes) do
          ref = "e#{length(acc) + 1}"

          row = %{
            "ref" => ref,
            "kind" => entry.kind,
            "representation" => entry.representation,
            "occurred_us" => entry.occurred_us,
            "role" => "source_data",
            "text" => bytes,
            "extent" => Map.get(entry, :extent, [0, byte_size(bytes)]),
            "full_bytes" => entry.full_bytes,
            "fidelity" => Map.get(entry, :fidelity, "source_text")
          }

          size = byte_size(JSON.encode!(row))

          fit_entry(used, size, row, entry, acc)
        else
          {acc, used}
        end
      end)

    evidence = Enum.reverse(evidence)
    refs = Map.new(evidence, fn {row, entry} -> {row["ref"], entry} end)

    %{
      manifest: manifest,
      refs: refs,
      candidates: %{},
      primary_refs: [],
      model: %{
        "purpose" => "interpret_work",
        "schema" => 1,
        "evidence" => Enum.map(evidence, &elem(&1, 0)),
        "coverage" => %{
          "included" => map_size(refs),
          "omitted" => length(entries) - map_size(refs)
        }
      }
    }
  end

  # A task is a candidate, not evidence of an affiliation. Its disclosed
  # summary is explicitly attributed to a prior revision, with independent
  # original references needed for any proposed resumption.
  def with_tasks(packet, primary, candidates) do
    ids = List.wrap(primary)

    primary_refs =
      for {ref, entry} <- Enum.sort_by(packet.refs, fn {_, e} -> {e.ord, e.id} end),
          entry.id in ids,
          do: ref

    {packet, _} =
      Enum.reduce(Enum.take(candidates, 4), {%{packet | primary_refs: primary_refs}, 1}, fn c,
                                                                                            {acc,
                                                                                             n} ->
        evidence =
          for {ref, entry} <- Enum.sort(acc.refs),
              entry.id == c.original and ref not in primary_refs,
              do: ref

        ref = "t#{n}"

        row = %{
          "ref" => ref,
          "basis" => "prior_hypothesis",
          "evidence" => evidence,
          "summary" => c.summary
        }

        model = Map.update(acc.model, "candidate_tasks", [row], &(&1 ++ [row]))

        if evidence != [] and byte_size(JSON.encode!(model)) <= @max_bytes do
          {%{
             acc
             | model: model,
               candidates: Map.put(acc.candidates, ref, Map.put(c, :evidence, evidence))
           }, n + 1}
        else
          {acc, n}
        end
      end)

    put_in(packet.model["primary"], primary_refs)
  end

  @doc "Bind persisted measurements to the exact supplied original extents."
  def with_measurements(packet, measured) do
    features = Map.get(measured, "features", %{})
    by_id = Map.new(packet.refs, fn {ref, e} -> {e.id, ref} end)

    events =
      for event <- Map.get(features, "events", []),
          ref = by_id[event["original"]],
          not is_nil(ref),
          do: Map.put(Map.drop(event, ["original", "ord"]), "ref", ref)

    transitions =
      for transition <- Map.get(features, "transitions", []),
          ids = Map.get(transition, "originals", []),
          ids != [],
          Enum.all?(ids, &Map.has_key?(by_id, &1)),
          do: Map.put(Map.delete(transition, "originals"), "refs", Enum.map(ids, &by_id[&1]))

    complete =
      Map.get(measured, "coverage") == "observed_members" and
        length(events) == length(Map.get(features, "events", []))

    sequence = activity_events(packet.refs, events)
    activity = if complete, do: supported_activity(sequence), else: []

    timeline = %{
      "events" => events,
      "transitions" => transitions,
      "coverage" => if(complete, do: "observed_members", else: "partial"),
      "relations" => activity
    }

    model = measurement_model(packet, timeline, sequence)

    if byte_size(JSON.encode!(model)) <= @max_bytes - 128 do
      packet |> Map.put(:relations, activity) |> Map.put(:model, model)
    else
      packet
      |> Map.put(:relations, [])
      |> put_in([:model, "measured_timeline"], %{"coverage" => "omitted", "relations" => []})
    end
  end

  # Opaque controls support only narrow relations. Give the model all included
  # rows in order, without private IDs, prior hypotheses or expected labels.
  defp measurement_model(packet, timeline, sequence) do
    if sequence != [] and Enum.all?(sequence, &opaque_button?(&1, packet.refs)) do
      %{
        "purpose" => "interpret_buttons",
        "schema" => 1,
        "events" => Jarvis.Core.ActivitySupport.model_rows(sequence),
        "coverage" => packet.model["coverage"]
      }
    else
      Map.put(packet.model, "measured_timeline", timeline)
    end
  end

  # Explicit source-provided operation identities are required. Unidentified
  # inputs, omissions, and gaps cannot establish a repeated operation.
  defp opaque_button?(nil, _), do: false

  defp opaque_button?(event, refs) do
    entry = refs[event.ref]

    entry.representation == "desktop.measured" and
      Map.has_key?(entry.fields, "control") and map_size(entry.fields) == 5
  end

  defp activity_events(refs, events) do
    alias Jarvis.Core.ActivitySupport.Event

    Enum.map(events, fn %{"ref" => ref} ->
      entry = refs[ref]

      case {entry.kind, Map.get(entry, :fields, %{})} do
        {"desktop.accessibility",
         %{"window" => window, "role" => role, "target" => target, "protected" => false}}
        when role in ["invoke", "blocker", "queue_ack", "interaction"] ->
          %Event{
            ref: ref,
            occurrence: entry.id,
            context: {"retained", window, 1},
            role:
              Map.fetch!(
                %{
                  "invoke" => :invoke,
                  "blocker" => :blocker,
                  "queue_ack" => :queue_ack,
                  "interaction" => :interaction
                },
                role
              ),
            target: target,
            basis: :observed
          }

        _ ->
          nil
      end
    end)
  end

  defp supported_activity(normalized) do
    alias Jarvis.Core.ActivitySupport

    # Do not bridge an unclassified observation. Keep the exact intervening
    # sequence visible to the same sufficiency predicate used for live activity.
    normalized
    |> Enum.chunk_by(&is_nil/1)
    |> Enum.reject(&Enum.any?(&1, fn e -> is_nil(e) end))
    |> Enum.flat_map(fn sequence ->
      for {relation, n} <- [retry: 3, queued: 2],
          window <- Enum.chunk_every(sequence, n, 1, :discard),
          selected = Enum.map(window, & &1.ref),
          {:ok, _} <- [ActivitySupport.check(relation, selected, hd(window).context, sequence)],
          do: %{"kind" => Atom.to_string(relation), "refs" => selected}
    end)
  end

  @doc "Exact non-content manifest of a frozen model decision."
  def input_manifest(packet, fingerprint, cutoff) do
    refs =
      for {ref, e} <- Enum.sort(packet.refs),
          do: %{
            "ref" => ref,
            "original" => e.id,
            "part" => e.key,
            "extent" => Map.get(e, :extent, [0, byte_size(e.bytes)]),
            "digest" => hash(e.bytes),
            "full_bytes" => e.full_bytes
          }

    candidates =
      for {ref, c} <- Enum.sort(packet.candidates),
          do: %{
            "ref" => ref,
            "task" => c.task,
            "revision" => c.revision,
            "artifact" => c.artifact,
            "current_revision" => c.current_revision,
            "current_artifact" => c.current_artifact,
            "claims" => Map.get(c, :inputs, []),
            "retry_original" => Map.get(c, :retry_original),
            "evidence" => c.evidence
          }

    %{
      "policy" => "working-decision-v2",
      "measured" => packet.manifest,
      "cut" => cutoff,
      "route" => fingerprint,
      "refs" => refs,
      "candidates" => candidates,
      "primary" => packet.primary_refs,
      "model_digest" => hash(:erlang.term_to_binary(packet.model, [:deterministic]))
    }
  end

  defp hash(bytes), do: Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)

  defp extend_group(group, row, compatible?, rest, groups) do
    older = hd(group)
    oldest = List.last(group)
    t = Enum.at(row, 5)
    start = Enum.at(oldest, 5)
    previous = Enum.at(older, 5)

    if length(group) < @max_members and is_integer(t) and is_integer(start) and
         is_integer(previous) and t >= previous and t - start <= 2_000_000 and
         compatible?.(older, row), do: [[row | group] | rest], else: [[row] | groups]
  end

  defp episode_coverage(gap?, omitted, interval) do
    if(gap? or omitted > 0 or is_nil(interval), do: "partial", else: "observed_members")
  end

  defp fit_entry(used, size, row, entry, acc) do
    if used + size <= @max_bytes - 8192,
      do: {[{row, entry} | acc], used + size},
      else: {acc, used}
  end
end
