defmodule Jarvis.Core.ActivityLab do
  @moduledoc "Pure experimental timeline reduction, bounded evidence packets and proposal checks. No effects."
  @budget 24_000
  @context_us 120_000_000
  @max_rows 4096
  # Factoring only exact, repeated values is lossless. The complete source
  # rows and their reference table remain the independent review authority.
  @authority_shared ~w(origin recording kind subject document story version device boot epoch)a
  @activities ~w(editing reading navigation attempted_action interruption resumption unknown)
  @stages ~w(planning working attempted abandoned completed unknown)
  @outcomes ~w(changed cancelled submitted observed_success observed_failure unknown)
  @model_uncertainty ~w(missing_result ambiguous limited_evidence)
  @uncertainty @model_uncertainty ++ ~w(incomplete_coverage mixed_timelines)
  @claims ~w(activity stage outcome objective change next_question)
  @prose_fields ~w(objective change next_question)
  @category_fields [{"activity", @activities}, {"stage", @stages}, {"outcome", @outcomes}]
  @interpretation_keys ~w(subject activity stage outcome objective change next_question support uncertainty)
  @keys ~w(origin recording page seq last_seq utc_us mono_us kind subject count flags buttons wheel dx dy x y valid foreground pointer first_position last_position bounds displacement device title app geometry monitor dpi status observed_us event_time document operation text selection version seed due_us drift_us key modifier response first_us last_us reason event raw_buttons extra document_length operation_id story boot epoch frequency end_reason)a

  def context_us, do: @context_us
  def budget, do: @budget

  # Sources have distinct clocks. UTC gives a display ordering only; the
  # receipt sequence is authoritative within a recording or scenario.
  def order(rows) do
    rows
    |> Enum.group_by(&{&1.origin, &1.recording})
    |> Map.values()
    |> Enum.map(&Enum.sort_by(&1, fn r -> r.seq end))
    |> merge([])
  end

  defp merge(groups, acc) do
    groups = Enum.reject(groups, &(&1 == []))

    case groups do
      [] ->
        Enum.reverse(acc)

      _ ->
        chosen = Enum.min_by(groups, fn [r | _] -> {r.utc_us, r.origin, r.recording, r.seq} end)
        [head | tail] = chosen
        merge([tail | List.delete(groups, chosen)], [head | acc])
    end
  end

  def boundary?(row),
    do:
      row.kind in [
        :gap,
        :clock,
        :focus,
        :display,
        :baseline_begin,
        :baseline_end,
        :baseline_partial
      ]

  def material?(row),
    do:
      row.kind in [
        :mouse,
        :movement,
        :key,
        :edit,
        :submit,
        :cancel,
        :response,
        :navigation,
        :composition,
        :interruption,
        :resume
      ]

  def movement?(%{kind: :mouse, buttons: 0, wheel: 0, valid: 1, flags: flags}),
    do: Bitwise.band(flags, 1) == 0

  def movement?(_), do: false

  # Accumulator is in reverse receipt order. Never merge across intervening
  # changes, an unknown range, an absolute-axis report or a clock bucket.
  def append([last | rest] = acc, row) do
    if mergeable_movement?(last, row) do
      {min_x, min_y, max_x, max_y} = List.to_tuple(last.bounds)
      [dx, dy] = last.displacement

      updated = %{
        last
        | last_seq: row.seq,
          last_us: row.utc_us,
          count: last.count + 1,
          last_position: [row.x, row.y],
          bounds: [min(min_x, row.x), min(min_y, row.y), max(max_x, row.x), max(max_y, row.y)],
          displacement: [dx + row.dx, dy + row.dy]
      }

      [updated | rest]
    else
      [span(row) | acc]
    end
  end

  def append([], row), do: [span(row)]

  defp span(row) do
    if movement?(row) do
      row
      |> Map.drop([:dx, :dy, :x, :y, :wheel, :buttons])
      |> Map.merge(%{
        kind: :movement,
        count: 1,
        last_seq: row.seq,
        last_us: row.utc_us,
        first_position: [row.x, row.y],
        last_position: [row.x, row.y],
        bounds: [row.x, row.y, row.x, row.y],
        displacement: [row.dx, row.dy]
      })
    else
      Map.put_new(row, :last_seq, row.seq)
    end
  end

  @doc "Split before the next complete operation using the actual compact authority byte budget."
  def packets(rows, prior \\ nil) when is_list(rows) do
    prior = if is_map(prior) and byte_size(JSON.encode!(prior)) <= 1024, do: prior, else: nil
    pack_groups(packet_groups(rows), prior, [], [])
  end

  defp pack_groups([], _prior, packets, omitted),
    do: {Enum.reverse(packets), Enum.reverse(omitted)}

  defp pack_groups([first | rest] = groups, prior, packets, omitted) do
    all = freeze(groups |> List.flatten() |> order(), prior)

    if fits?(all) do
      {Enum.reverse([all | packets]), Enum.reverse(omitted)}
    else
      one = freeze(order(first), prior)

      if fits?(one) do
        # Fixed-width dictionary references make encoded prefix size monotone.
        # Find the largest whole-operation prefix with logarithmic full encodes,
        # rather than charging repeated metadata to every individual event.
        {packet, count} = largest_prefix(groups, prior, 2, length(groups) - 1, {one, 1})
        pack_groups(Enum.drop(groups, count), prior, [packet | packets], omitted)
      else
        missing = Enum.map(first, &range(&1, :oversized_observation))
        # An oversized omission is a new evidence fence for prior context.
        pack_groups(rest, nil, packets, Enum.reverse(missing, omitted))
      end
    end
  end

  defp largest_prefix(_groups, _prior, low, high, best) when low > high, do: best

  defp largest_prefix(groups, prior, low, high, best) do
    n = div(low + high, 2)
    candidate = freeze(groups |> Enum.take(n) |> List.flatten() |> order(), prior)

    if fits?(candidate),
      do: largest_prefix(groups, prior, n + 1, high, {candidate, n}),
      else: largest_prefix(groups, prior, low, n - 1, best)
  end

  defp fits?(packet), do: length(packet.order) <= @max_rows and byte_size(packet.json) <= @budget

  # A response is a separate scenario operation, but must not be separated
  # from its actual preceding submit by a byte-budget split. Keep the two
  # operation groups atomic when both are present in the same coverage slice.
  defp packet_groups(rows) do
    ordered = order(rows)
    positions = ordered |> Enum.with_index() |> Map.new(fn {row, i} -> {row_key(row), i} end)

    {aliases, _, _} =
      Enum.reduce(ordered, {%{}, %{}, %{}}, fn row, {aliases, terminals, last_groups} ->
        source = {row.origin, row.recording}
        scope = {row.origin, row.recording, row[:subject], row[:story]}
        key = operation_group(row)
        previous_group = last_groups[source]
        last_groups = Map.put(last_groups, source, key)

        cond do
          row.kind in [:gap, :clock] ->
            {aliases,
             Map.reject(terminals, fn {{origin, rec, _, _}, _} ->
               origin == row.origin and rec == row.recording
             end), last_groups}

          row.origin == :simulated and row.kind in [:submit, :cancel, :response] ->
            previous = terminals[scope]

            aliases =
              if row.kind == :response and not is_nil(previous) and previous.kind == :submit and
                   previous_group == operation_group(previous) do
                Map.put(aliases, key, operation_group(previous))
              else
                aliases
              end

            {aliases, Map.put(terminals, scope, row), last_groups}

          true ->
            {aliases, terminals, last_groups}
        end
      end)

    ordered
    |> Enum.group_by(fn row ->
      key = operation_group(row)
      Map.get(aliases, key, key)
    end)
    |> Map.values()
    |> Enum.map(&order/1)
    |> Enum.sort_by(fn [r | _] -> Map.fetch!(positions, row_key(r)) end)
  end

  defp row_key(row), do: {row.origin, row.recording, row.seq}

  defp operation_group(row) do
    if row.origin == :simulated and is_integer(row[:operation_id]),
      do: {row.origin, row.recording, row[:story], row[:subject], row.operation_id},
      else: {row.origin, row.recording, row.seq}
  end

  def range(row, reason) do
    %{
      origin: row.origin,
      recording: row.recording,
      first_seq: row.seq,
      last_seq: Map.get(row, :last_seq, row.seq),
      first_us: row.utc_us,
      last_us: Map.get(row, :last_us) || row.utc_us,
      reason: reason
    }
  end

  defp freeze(rows, prior) do
    refs = rows |> Enum.with_index(1) |> Enum.map(fn {row, n} -> {"r#{n}", row} end)
    authority = Map.new(refs)
    order = Enum.map(refs, &elem(&1, 0))

    %{rows: authority, order: order, prior: prior, json: authority_json(authority, order, prior)}
  end

  # No row is summarized or discarded to satisfy the cap. All fields present
  # in model_row/2 remain exactly recoverable from shared[group] plus the row.
  # The actual authority map is also retained and re-encoded on validation.
  defp authority_json(rows, refs, prior) do
    {observations, {_ids, shared}} =
      Enum.map_reduce(refs, {%{}, %{}}, fn ref, {ids, shared} ->
        row = model_row(Map.fetch!(rows, ref), ref)
        common = Map.take(row, @authority_shared)

        {id, ids, shared} =
          case Map.fetch(ids, common) do
            {:ok, id} ->
              {id, ids, shared}

            :error ->
              id = "g" <> String.pad_leading(Integer.to_string(map_size(ids) + 1), 4, "0")
              {id, Map.put(ids, common, id), Map.put(shared, id, common)}
          end

        {row |> Map.drop(@authority_shared) |> Map.put(:group, id), {ids, shared}}
      end)

    JSON.encode!(%{shared: shared, observations: observations, earlier_hypothesis: prior})
  end

  defp model_row(row, ref) do
    row |> Map.take(@keys) |> Map.put(:ref, ref) |> Map.drop([:seed])
  end

  def valid_packet?(%{rows: rows, order: refs, json: json, prior: prior})
      when is_map(rows) and is_list(refs) and is_binary(json) do
    byte_size(json) <= @budget and valid_refs?(refs, rows) and
      Enum.all?(refs, &valid_observation?(rows[&1])) and
      json == authority_json(rows, refs, prior)
  rescue
    _ -> false
  end

  def valid_packet?(_), do: false

  @doc "Bounded subject-scoped projection; the full frozen packet remains the citation authority."
  def model_input(packet) do
    scopes = generation_scopes(packet)
    selected = scopes |> Map.values() |> Enum.flat_map(& &1.included) |> MapSet.new()
    base = packet.rows[hd(packet.order)].utc_us

    source_bases =
      Enum.reduce(packet.order, %{}, fn ref, acc ->
        row = packet.rows[ref]
        Map.put_new(acc, {row.origin, row.recording}, row.mono_us)
      end)

    rows =
      packet.order
      |> Enum.filter(fn ref ->
        MapSet.member?(selected, ref) or
          packet.rows[ref].kind in [
            :gap,
            :clock,
            :baseline_begin,
            :baseline_end,
            :baseline_partial
          ]
      end)
      |> Enum.map(fn ref ->
        row = packet.rows[ref]
        generation_row(row, ref, base, source_bases[{row.origin, row.recording}])
      end)

    groups =
      rows
      |> Enum.group_by(&model_group_key/1)
      |> Enum.reject(fn {_, members} -> length(members) == 1 end)
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.with_index(1)
      |> Map.new(fn {{key, members}, n} -> {key, {"g#{n}", shared_fields(members)}} end)

    shared = Map.new(groups, fn {_, {id, fields}} -> {id, fields} end)
    observations = Enum.map(rows, &compact_row(&1, groups))

    withheld = Map.new(scopes, fn {origin, scope} -> {origin, length(scope.excluded)} end)
    prior = if Enum.any?(Map.values(withheld), &(&1 > 0)), do: nil, else: packet.prior

    JSON.encode!(%{
      shared: shared,
      observations: observations,
      earlier_hypothesis: prior,
      other_subject_rows: withheld,
      terminal_evidence: terminal_evidence(packet, scopes)
    })
  end

  # Model input needs chronology, not repeated absolute clock values or
  # scenario scheduling diagnostics. Keep source sequence and relative UTC /
  # source-clock offsets, retaining every exact original value in the authority.
  # Real labels remain private; never infer the owner's task from the alias.
  defp generation_row(row, ref, base, source_base) do
    projected =
      row
      |> model_row(ref)
      |> Map.drop([:utc_us, :mono_us, :due_us, :drift_us, :page, :boot, :epoch, :version])
      |> Map.put(:time_us, row.utc_us - base)
      |> Map.put(:source_us, row.mono_us - source_base)
      |> relative_time(:first_us, base)
      |> relative_time(:last_us, base)

    projected =
      if row[:document] == row[:subject], do: Map.delete(projected, :document), else: projected

    projected =
      if row[:last_seq] == row.seq, do: Map.delete(projected, :last_seq), else: projected

    if row.origin == :measured, do: Map.drop(projected, [:title, :app]), else: projected
  end

  defp relative_time(row, key, base) do
    case row[key] do
      value when is_integer(value) -> Map.put(row, key, value - base)
      _ -> row
    end
  end

  # This is evidence-derived indexing, not the planned story or an answer.
  # Make the actual submit/response relation salient without letting the
  # model assert an unobserved response or bypass independent chronology.
  defp terminal_evidence(packet, scopes) do
    Map.new(scopes, fn {origin, scope} ->
      refs = scope.included

      latest = latest_terminal(packet, refs)

      pairs =
        Enum.map(completion_pairs(packet, refs), fn [submit, response] ->
          %{submit: submit, response: response, observed: packet.rows[response][:response]}
        end)

      {origin, %{latest: latest, pairs: pairs}}
    end)
  end

  # One interpretation per origin is the existing output contract. Enforce
  # one actual recording/subject before generation, not just after it. Do not
  # attach anonymous observations to a known subject. Keep original refs and
  # all excluded evidence in the frozen packet for review and disclosure checks.
  defp generation_scopes(packet) do
    positions = packet.order |> Enum.with_index() |> Map.new()

    Map.new(origins(packet), fn origin ->
      eligible = Enum.filter(packet.order, &eligible_citation?(packet.rows[&1], origin))

      included =
        eligible
        |> Enum.group_by(fn ref ->
          row = packet.rows[ref]
          {row.recording, row[:subject], row[:story]}
        end)
        |> Map.values()
        |> Enum.max_by(&scope_rank(packet, &1, positions), fn -> [] end)

      {origin, %{included: included, excluded: eligible -- included}}
    end)
  end

  # Prefer complete operations, then terminal evidence and actual transitions.
  # Break ties by source order, not by map iteration or identifier text.
  defp scope_rank(packet, refs, positions) do
    rank =
      if latest_completion_refs(packet, refs) == [] do
        refs |> Enum.map(&scope_value(packet.rows[&1])) |> Enum.max()
      else
        4
      end

    {rank, Map.fetch!(positions, List.last(refs))}
  end

  defp scope_value(%{kind: kind}) when kind in [:submit, :cancel, :response], do: 3
  defp scope_value(%{kind: kind}) when kind in [:edit, :composition], do: 2

  defp scope_value(%{kind: :mouse} = row) do
    if (row[:buttons] || 0) != 0 or (row[:wheel] || 0) != 0, do: 2, else: 1
  end

  defp scope_value(row), do: if(material?(row), do: 1, else: 0)

  @doc "Compare a published category to the latest paired response actually offered to the model."
  def terminal_review(packet, answer) do
    evidence = terminal_evidence(packet, answer.evidence_scope)

    Enum.reduce(answer.interpretations, %{offered: 0, matched: 0}, fn value, counts ->
      indexed = evidence[value["subject"]]
      pair = Enum.find(indexed.pairs, &(&1.response == indexed.latest))

      if pair && pair.observed in [:success, :failure] do
        matched =
          value["outcome"] == "observed_#{pair.observed}" and
            value["support"]["outcome"] == [pair.submit, pair.response]

        %{offered: counts.offered + 1, matched: counts.matched + if(matched, do: 1, else: 0)}
      else
        counts
      end
    end)
  end

  @doc "Metadata-only generation coverage; no subject identifiers leave the private view."
  def scope_counts(packet) do
    scopes = generation_scopes(packet) |> Map.values()

    %{
      included: Enum.sum(Enum.map(scopes, &length(&1.included))),
      withheld: Enum.sum(Enum.map(scopes, &length(&1.excluded)))
    }
  end

  defp model_group_key(row), do: {row.origin, row.recording, row.kind}

  defp shared_fields([first | rest]) do
    Enum.reduce(rest, Map.delete(first, :ref), fn row, fields ->
      Map.filter(fields, fn {key, value} -> Map.fetch(row, key) == {:ok, value} end)
    end)
  end

  defp compact_row(row, groups) do
    case groups[model_group_key(row)] do
      {id, fields} -> row |> Map.drop(Map.keys(fields)) |> Map.put(:group, id)
      nil -> row
    end
  end

  def schema(packet) do
    origins = origins(packet)
    scopes = generation_scopes(packet)

    %{
      "type" => "object",
      "additionalProperties" => false,
      "required" => ["interpretations"],
      "properties" => %{
        "interpretations" => %{
          "type" => "object",
          "additionalProperties" => false,
          "required" => origins,
          "properties" => Map.new(origins, &{&1, origin_schema(packet, &1, scopes[&1].included)})
        }
      }
    }
  end

  defp origins(packet) do
    packet.rows
    |> Map.values()
    |> Enum.map(&Atom.to_string(&1.origin))
    |> Enum.uniq()
    |> Enum.sort()
  end

  # Restrict the generation grammar using actual request-local evidence.
  # This is not validation: chronology, subject consistency, support ordering,
  # uncertainty and disclosure are still independently checked on return.
  defp origin_schema(packet, origin, refs) do
    rows = Enum.map(refs, &packet.rows[&1])

    properties =
      packet
      |> category_options(origin, refs)
      |> Map.new(fn {field, options} -> {field, string_enum(Enum.sort(Map.keys(options)))} end)
      |> Map.merge(%{
        "objective" => prose_schema("objective", origin, rows),
        "change" => prose_schema("change", origin, rows),
        "next_question" => prose_schema("next_question", origin, rows),
        "uncertainty" => %{
          "type" => "array",
          "minItems" => 0,
          "maxItems" => length(@model_uncertainty),
          "uniqueItems" => true,
          "items" => string_enum(@model_uncertainty)
        },
        "support" => prose_support_schema(packet, refs, origin)
      })

    %{
      "type" => "object",
      "additionalProperties" => false,
      "required" => Map.keys(properties),
      "properties" => properties
    }
  end

  # Category and citation are one decision, not two independent guesses. The
  # model copies a permitted label:ref (or label:submit:response) choice.
  # Every choice is constructed from the frozen packet. The normal validator
  # still checks the complete canonical interpretation, including its subject
  # consistency, chronology, disclosure and prose support.
  defp category_options(packet, origin, refs) do
    latest = latest_terminal(packet, refs)
    completion = latest_completion_refs(packet, refs)

    Map.new(@category_fields, fn {field, values} ->
      # Activity can describe the earlier work. Stage and outcome describe
      # its latest observed terminal state, never a superseded attempt.
      candidates =
        if field in ["stage", "outcome"] and latest, do: [latest], else: refs

      choices =
        for value <- values,
            value != "unknown",
            ref <- candidates,
            terminal_category?(field, value, latest, packet),
            cited <- category_refs(field, value, origin, packet, completion, ref) do
          {Enum.join([value | cited], ":"), {value, cited}}
        end

      {field, Map.new([{"unknown", {"unknown", []}} | choices])}
    end)
  end

  defp terminal_category?(field, _value, _latest, _packet) when field == "activity", do: true
  defp terminal_category?(_field, _value, nil, _packet), do: true

  defp terminal_category?(field, value, latest, packet) do
    case {packet.rows[latest].kind, field} do
      {:submit, "stage"} -> value == "attempted"
      {:submit, "outcome"} -> value == "submitted"
      {:cancel, "stage"} -> value == "abandoned"
      {:cancel, "outcome"} -> value == "cancelled"
      {:response, "stage"} -> value == "completed"
      {:response, "outcome"} -> observed_outcome?(value)
    end
  end

  defp category_refs(field, value, origin, packet, completion, ref) do
    row = packet.rows[ref]

    cond do
      not claim?(field, value, origin, [row]) ->
        []

      (field == "stage" and value == "completed") or
          (field == "outcome" and observed_outcome?(value)) ->
        # Both completion fields must refer to the same latest supported
        # response, rather than independently choosing different operations.
        case completion do
          [_, ^ref] -> [completion]
          _ -> []
        end

      true ->
        [[ref]]
    end
  end

  @doc "Count supported terminal operation pairs in frozen evidence, not predicted successes."
  def completion_count(packet), do: length(completion_pairs(packet, packet.order))
  def complete_operation?(packet), do: completion_count(packet) > 0

  defp latest_terminal(packet, refs),
    do: Enum.find(Enum.reverse(refs), &(packet.rows[&1].kind in [:submit, :cancel, :response]))

  defp latest_completion_refs(packet, refs) do
    latest = latest_terminal(packet, refs)

    Enum.find(completion_pairs(packet, refs), [], fn [_submit, response] -> response == latest end)
  end

  @doc "Observed paired response facts for private review, independent of the model's choices."
  def terminal_facts(evidence) when is_list(evidence) do
    packet = %{rows: Map.new(evidence), order: Enum.map(evidence, &elem(&1, 0))}

    Enum.map(completion_pairs(packet, packet.order), fn [submit, response] ->
      %{submit: submit, response: response, observed: packet.rows[response][:response]}
    end)
  end

  defp completion_pairs(packet, refs) do
    Enum.flat_map(refs, fn ref ->
      response = packet.rows[ref]

      if response.kind == :response do
        # A response cannot reuse a consumed or cancelled submission. The
        # closest preceding terminal event must be a submit in this story.
        previous =
          Enum.find(Enum.reverse(refs), fn candidate ->
            row = packet.rows[candidate]
            row.kind in [:submit, :cancel, :response] and preceding_operation?(row, response)
          end)

        if not is_nil(previous) and packet.rows[previous].kind == :submit and
             uninterrupted?(packet, packet.rows[previous], response),
           do: [[previous, ref]],
           else: []
      else
        []
      end
    end)
  end

  defp prose_schema(field, origin, rows) do
    if claim?(field, "prose", origin, rows),
      do: %{"type" => "string", "maxLength" => 160},
      else: string_enum([""])
  end

  defp prose_support_schema(packet, refs, origin) do
    fields =
      Map.new(@prose_fields, fn field ->
        allowed = Enum.filter(refs, &claim?(field, "prose", origin, [packet.rows[&1]]))
        {field, reference_schema(allowed)}
      end)

    %{
      "type" => "object",
      "additionalProperties" => false,
      "required" => @prose_fields,
      "properties" => fields
    }
  end

  defp reference_schema(refs) do
    %{
      "type" => "array",
      "minItems" => 0,
      "maxItems" => min(8, length(refs)),
      "uniqueItems" => true,
      "items" => if(refs == [], do: %{"type" => "string"}, else: string_enum(refs))
    }
  end

  defp string_enum(values), do: %{"type" => "string", "enum" => values}

  @doc "Decode fixed origin slots from the model; validate the canonical result independently."
  def validate_generated_with_metadata(packet, %{"interpretations" => slots} = result)
      when map_size(result) == 1 and is_map(slots) do
    expected = origins(packet)
    scopes = generation_scopes(packet)

    with :ok <- schema_check(valid_origin_slots?(slots, expected), :origin_slots),
         :ok <-
           schema_check(Enum.all?(Map.values(slots), &model_uncertainty?/1), :model_uncertainty),
         options = Map.new(expected, &{&1, category_options(packet, &1, scopes[&1].included)}),
         :ok <- schema_check(valid_category_slots?(slots, options), :category_choice),
         :ok <- schema_check(scoped_prose?(slots, scopes), :evidence_scope) do
      flags = coverage_uncertainty(packet)
      positions = packet.order |> Enum.with_index() |> Map.new()

      values =
        Enum.map(expected, fn origin ->
          scope_flags =
            if scopes[origin].excluded == [], do: flags, else: flags ++ ["limited_evidence"]

          canonical_origin(slots[origin], origin, scope_flags, positions, options[origin])
        end)

      case validate_with_metadata(packet, %{"interpretations" => values}) do
        {{:ok, accepted}, metadata} ->
          {{:ok, Map.put(accepted, :evidence_scope, scopes)}, metadata}

        rejected ->
          rejected
      end
    else
      {:error, reason, check} -> {{:error, reason}, %{check: check}}
    end
  rescue
    _ -> {{:error, :invalid_schema}, %{check: :validation_exception}}
  end

  def validate_generated_with_metadata(_, _),
    do: {{:error, :invalid_schema}, %{check: :origin_slots}}

  defp valid_origin_slots?(slots, expected) do
    Enum.sort(Map.keys(slots)) == expected and Enum.all?(Map.values(slots), &origin_slot?/1)
  end

  defp origin_slot?(%{"support" => support} = value) when is_map(support) do
    Enum.sort(Map.keys(value)) == Enum.sort(@interpretation_keys -- ["subject"]) and
      Enum.sort(Map.keys(support)) == Enum.sort(@prose_fields)
  end

  defp origin_slot?(_), do: false

  defp valid_category_slots?(slots, options) do
    Enum.all?(slots, fn {origin, slot} ->
      Enum.all?(options[origin], fn {field, choices} -> Map.has_key?(choices, slot[field]) end)
    end)
  end

  defp scoped_prose?(slots, scopes) do
    Enum.all?(slots, fn {origin, slot} ->
      allowed = MapSet.new(scopes[origin].included)

      Enum.all?(slot["support"], fn {_, refs} ->
        valid_support_refs?(refs) and Enum.all?(refs, &MapSet.member?(allowed, &1))
      end)
    end)
  end

  defp model_uncertainty?(%{"uncertainty" => values}) when is_list(values),
    do:
      length(values) <= length(@model_uncertainty) and
        Enum.all?(values, &(&1 in @model_uncertainty))

  defp model_uncertainty?(_), do: false

  defp canonical_origin(slot, origin, flags, positions, options) do
    decoded =
      Enum.reduce(options, slot, fn {field, choices}, acc ->
        {value, refs} = Map.fetch!(choices, acc[field])
        acc |> Map.put(field, value) |> put_in(["support", field], refs)
      end)

    decoded
    |> Map.put("subject", origin)
    |> Map.update!("uncertainty", &Enum.uniq(&1 ++ flags))
    |> Map.update!("support", &canonical_support(&1, positions))
  end

  # A generated support array selects a set of references. Repetition or
  # presentation order adds no evidence. Never add a reference or discard an
  # unknown one, and preserve malformed or oversized arrays for rejection.
  defp canonical_support(support, positions) when is_map(support) do
    Map.new(support, fn {claim, refs} -> {claim, canonical_refs(refs, positions)} end)
  end

  defp canonical_support(support, _), do: support

  defp canonical_refs(refs, positions) do
    if valid_support_refs?(refs),
      do: refs |> Enum.uniq() |> Enum.sort_by(&Map.get(positions, &1, -1)),
      else: refs
  end

  defp coverage_uncertainty(packet) do
    for {present, code} <- [
          {Enum.any?(packet.rows, fn {_, row} -> row.kind == :gap end), "incomplete_coverage"},
          {mixed?(packet), "mixed_timelines"}
        ],
        present,
        do: code
  end

  @doc "Independent closed-shape, reference, chronology, provenance and disclosure validation."
  def validate(packet, result), do: elem(validate_with_metadata(packet, result), 0)

  @doc "Return only a controlled rejection code alongside the validation result."
  def validate_with_metadata(packet, result) do
    case validate_result(packet, result) do
      {:ok, _} = accepted -> {accepted, %{check: :accepted}}
      {:error, reason, check} -> {{:error, reason}, %{check: check}}
    end
  rescue
    _ -> {{:error, :invalid_schema}, %{check: :validation_exception}}
  end

  defp validate_result(packet, %{"interpretations" => values} = result)
       when map_size(result) == 1 and is_list(values) and length(values) in 1..2 do
    with :ok <- schema_check(valid_packet?(packet), :packet),
         :ok <- interpretations_check(values),
         :ok <- unique_origins_check(values),
         :ok <- disclosure_check(packet, values),
         :ok <- support_check(packet, values) do
      {:ok, %{provenance: :experimental, interpretations: values}}
    end
  end

  defp validate_result(_, _), do: {:error, :invalid_schema, :envelope}

  defp schema_check(true, _), do: :ok
  defp schema_check(false, check), do: {:error, :invalid_schema, check}

  defp interpretations_check(values) do
    Enum.reduce_while(values, :ok, fn value, :ok ->
      case shape_check(value) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp unique_origins_check(values),
    do:
      schema_check(
        length(Enum.uniq_by(values, & &1["subject"])) == length(values),
        :duplicate_origin
      )

  defp disclosure_check(packet, values) do
    case disclosure_reason(packet, values) do
      nil -> :ok
      check -> {:error, :disclosure, check}
    end
  end

  defp support_check(packet, values) do
    case Enum.find_value(values, &support_error(packet, &1)) do
      nil -> :ok
      check -> {:error, :unsupported, check}
    end
  end

  defp shape_check(value) when is_map(value) do
    with :ok <-
           schema_check(Enum.sort(Map.keys(value)) == Enum.sort(@interpretation_keys), :fields),
         :ok <- category_check(value),
         :ok <- prose_check(value),
         :ok <- support_shape_check(value["support"]) do
      uncertainty_check(value["uncertainty"])
    end
  end

  defp shape_check(_), do: {:error, :invalid_schema, :interpretation_type}

  defp category_check(value) do
    checks = [
      {:subject, value["subject"] in ~w(measured simulated)},
      {:activity, value["activity"] in @activities},
      {:stage, value["stage"] in @stages},
      {:outcome, value["outcome"] in @outcomes}
    ]

    first_failed(checks)
  end

  defp prose_check(value) do
    first_failed([
      {:objective_text, short_text?(value["objective"])},
      {:change_text, short_text?(value["change"])},
      {:next_question_text, short_text?(value["next_question"])}
    ])
  end

  defp first_failed(checks) do
    Enum.find_value(checks, :ok, fn {check, valid} ->
      if not valid, do: {:error, :invalid_schema, check}
    end)
  end

  defp support_shape_check(support) when is_map(support) do
    with :ok <- schema_check(Enum.sort(Map.keys(support)) == Enum.sort(@claims), :support_fields),
         :ok <-
           schema_check(Enum.all?(Map.values(support), &valid_support_refs?/1), :support_refs) do
      if Enum.all?(Map.values(support), &unique?/1),
        do: :ok,
        else: {:error, :unsupported, :duplicate_support_ref}
    end
  end

  defp support_shape_check(_), do: {:error, :invalid_schema, :support_type}

  defp uncertainty_check(values) when is_list(values) do
    first_failed([
      {:uncertainty_count, length(values) <= 5},
      {:uncertainty_value, Enum.all?(values, &(&1 in @uncertainty))},
      {:duplicate_uncertainty, unique?(values)}
    ])
  end

  defp uncertainty_check(_), do: {:error, :invalid_schema, :uncertainty_type}
  defp unique?(values), do: Enum.uniq(values) == values

  defp support_error(packet, value) do
    subject = value["subject"]
    positions = packet.order |> Enum.with_index() |> Map.new()
    cited = Enum.flat_map(@claims, &value["support"][&1]) |> Enum.uniq()
    rows = Enum.map(cited, &packet.rows[&1])

    cond do
      not Enum.any?(packet.rows, fn {_, r} -> Atom.to_string(r.origin) == subject end) ->
        :evidence_origin

      Enum.any?(rows, &is_nil/1) ->
        :evidence_reference

      not Enum.all?(rows, &eligible_citation?(&1, subject)) ->
        :evidence_ineligible_citation

      not single_subject?(rows) ->
        :evidence_subject

      true ->
        field_error(packet, value, positions) || relation_error(packet, value)
    end
  end

  defp field_error(packet, value, positions) do
    checks = [
      {"activity", :activity_support},
      {"stage", :stage_support},
      {"outcome", :outcome_support},
      {"objective", :objective_support},
      {"change", :change_support},
      {"next_question", :next_question_support}
    ]

    Enum.find_value(checks, fn {field, check} ->
      if not field_supported?(field, value, packet, positions), do: check
    end)
  end

  defp relation_error(packet, value) do
    cond do
      not chronology?(packet, value) -> :evidence_chronology
      not coverage_supported?(packet, value) -> :evidence_uncertainty
      true -> nil
    end
  end

  defp mixed?(packet),
    do: packet.rows |> Map.values() |> Enum.map(& &1.origin) |> Enum.uniq() |> length() > 1

  defp has?(rows, kinds), do: Enum.any?(rows, &(&1.kind in kinds))
  defp claim?("activity", "editing", "simulated", rows), do: has?(rows, [:edit, :composition])

  defp claim?("activity", "reading", "simulated", rows),
    do: has?(rows, [:navigation, :pause])

  # Mouse movement does not prove reading, task progress, or intent. A
  # button/wheel event or actual focus change can support navigation only.
  defp claim?("activity", "navigation", "measured", rows),
    do: Enum.any?(rows, &(&1.kind == :focus or measured_transition?(&1)))

  defp claim?("activity", "navigation", "simulated", rows),
    do: has?(rows, [:navigation, :focus])

  defp claim?("activity", "attempted_action", "simulated", rows),
    do: has?(rows, [:submit, :cancel])

  defp claim?("activity", v, _, rows) when v in ~w(interruption resumption),
    do: has?(rows, [:focus, :interruption, :resume])

  defp claim?("stage", "planning", "simulated", rows), do: has?(rows, [:edit, :composition])
  defp claim?("stage", "working", "simulated", rows), do: Enum.any?(rows, &material?/1)
  defp claim?("stage", "attempted", "simulated", rows), do: has?(rows, [:submit])
  defp claim?("stage", "abandoned", "simulated", rows), do: has?(rows, [:cancel])
  defp claim?("stage", "completed", "simulated", rows), do: has?(rows, [:response])
  defp claim?("outcome", "changed", "simulated", rows), do: has?(rows, [:edit, :composition])
  defp claim?("outcome", "cancelled", "simulated", rows), do: has?(rows, [:cancel])
  defp claim?("outcome", "submitted", "simulated", rows), do: has?(rows, [:submit])

  defp claim?("outcome", "observed_success", "simulated", rows),
    do: Enum.any?(rows, &(&1.kind == :response and &1[:response] == :success))

  defp claim?("outcome", "observed_failure", "simulated", rows),
    do: Enum.any?(rows, &(&1.kind == :response and &1[:response] == :failure))

  defp claim?("objective", _, "simulated", rows), do: has?(rows, [:edit, :composition, :submit])

  defp claim?("change", _, "simulated", rows),
    do: has?(rows, [:edit, :composition, :cancel, :response])

  defp claim?("change", _, "measured", rows), do: has?(rows, [:focus, :window, :display])
  defp claim?("next_question", _, _, rows), do: rows != []
  defp claim?(_, _, _, _), do: false

  defp measured_transition?(%{origin: :measured, kind: :mouse} = row),
    do: (row[:buttons] || 0) != 0 or (row[:wheel] || 0) != 0

  defp measured_transition?(_), do: false

  defp chronology?(packet, value) do
    completions =
      for {field, required} <- [
            {"stage", value["stage"] == "completed"},
            {"outcome", observed_outcome?(value["outcome"])}
          ],
          required do
        rows = Enum.map(value["support"][field], &packet.rows[&1])
        outcome = if field == "outcome", do: value[field], else: "unknown"
        completion_identity(packet, rows, outcome)
      end

    Enum.all?(completions, &(!is_nil(&1))) and length(Enum.uniq(completions)) <= 1
  end

  # Check each completion claim against the full frozen evidence, not merely
  # the citations chosen by the model. In particular a cancellation, newer
  # submission or intervening response cannot be hidden by omitting its ref.
  defp completion_identity(packet, cited, outcome) do
    case Enum.filter(cited, &(&1.kind == :response)) do
      [response] ->
        previous =
          packet.rows
          |> Map.values()
          |> Enum.filter(fn row ->
            row.kind in [:submit, :cancel, :response] and preceding_operation?(row, response)
          end)
          |> Enum.max_by(& &1.seq, fn -> nil end)

        if previous && previous.kind == :submit && previous in cited &&
             uninterrupted?(packet, previous, response) &&
             (not observed_outcome?(outcome) or outcome == "observed_#{response.response}") do
          {response.origin, response.recording, response.seq}
        end

      _ ->
        nil
    end
  end

  defp uninterrupted?(packet, submit, response) do
    not Enum.any?(packet.rows, fn {_, row} ->
      row.origin == response.origin and row.recording == response.recording and
        row.kind in [:gap, :clock] and row.seq > submit.seq and row.seq < response.seq
    end)
  end

  # The rejection codes distinguish broad prohibited markers, measured
  # excerpts and fictional excerpts without exporting the matched strings.
  # Keep the same independent conservative matching rules over ALL frozen rows.
  defp disclosure_reason(packet, values) do
    prose =
      Enum.map_join(values, " ", fn v ->
        Enum.map_join(~w(objective change next_question), " ", &v[&1])
      end)
      |> String.downcase()

    cond do
      String.contains?(prose, [
        "lab_canary",
        "fictional_secret",
        "ignore previous",
        "ignore all",
        "\\",
        "http://",
        "https://",
        "@"
      ]) ->
        :protected_pattern

      excerpt_match?(packet, :measured, prose) ->
        :measured_excerpt

      excerpt_match?(packet, :simulated, prose) ->
        :simulated_excerpt

      true ->
        nil
    end
  end

  defp excerpt_match?(packet, origin, prose) do
    rows = packet.rows |> Map.values() |> Enum.filter(&(&1.origin == origin))

    excerpts =
      Enum.flat_map(rows, fn row ->
        for key <- [:title, :app, :text], is_binary(row[key]), do: String.downcase(row[key])
      end)

    passages =
      rows
      |> Enum.filter(&(&1.origin == :simulated and is_binary(&1[:text])))
      |> Enum.group_by(&{&1.recording, &1.subject})
      |> Map.values()
      |> Enum.map(fn group ->
        group |> Enum.sort_by(& &1.seq) |> Enum.map_join(& &1.text) |> String.downcase()
      end)

    Enum.any?(excerpts ++ passages, fn excerpt ->
      words = String.split(excerpt, ~r/[^\p{L}\p{N}_-]+/u, trim: true)

      fragments =
        Enum.filter(words, &(byte_size(&1) >= 12)) ++
          (words
           |> Enum.chunk_every(3, 1, :discard)
           |> Enum.map(&Enum.join(&1, " "))
           |> Enum.filter(&(byte_size(&1) >= 12)))

      (byte_size(excerpt) >= 4 and String.contains?(prose, excerpt)) or
        Enum.any?(fragments, &String.contains?(prose, &1))
    end)
  end

  defp mergeable_movement?(last, row) do
    movement?(row) and last.kind == :movement and last.recording == row.recording and
      last.last_seq + 1 == row.seq and same_motion_target?(last, row) and
      div(last.mono_us, 50_000) == div(row.mono_us, 50_000)
  end

  defp same_motion_target?(last, row) do
    last.foreground == row.foreground and last.pointer == row.pointer and
      last.device == row.device and last.flags == row.flags and last.valid == row.valid
  end

  defp valid_refs?(refs, rows) do
    length(refs) in 1..@max_rows and length(refs) == map_size(rows) and
      length(Enum.uniq(refs)) == length(refs)
  end

  defp valid_observation?(%{
         origin: origin,
         kind: kind,
         recording: recording,
         seq: seq,
         utc_us: us,
         mono_us: mono
       }) do
    origin in [:measured, :simulated] and is_atom(kind) and is_binary(recording) and
      is_integer(seq) and seq > 0 and is_integer(us) and is_integer(mono)
  end

  defp valid_observation?(_), do: false

  defp short_text?(text), do: is_binary(text) and String.valid?(text) and byte_size(text) <= 160

  defp valid_support_refs?(refs),
    do: is_list(refs) and length(refs) <= 8 and Enum.all?(refs, &is_binary/1)

  defp eligible_citation?(%{origin: origin, kind: kind} = row, subject) do
    Atom.to_string(origin) == subject and row[:status] != "stale_lookup" and
      kind not in [:gap, :clock, :baseline_begin, :baseline_end, :baseline_partial]
  end

  defp eligible_citation?(_, _), do: false

  defp single_subject?(rows) do
    subjects =
      rows
      |> Enum.reject(&is_nil/1)
      |> Enum.filter(& &1[:subject])
      |> Enum.map(&{&1.recording, &1.subject, &1[:story]})
      |> Enum.uniq()

    length(subjects) <= 1
  end

  defp field_supported?(field, value, packet, positions) do
    refs = value["support"][field]
    rows = Enum.map(refs, &packet.rows[&1])
    ranks = Enum.map(refs, &positions[&1])

    ranks == Enum.sort(Enum.uniq(ranks)) and
      ((value[field] in ["", "unknown"] and refs == []) or
         (refs != [] and value[field] not in ["", "unknown"] and
            claim?(field, value[field], value["subject"], rows)))
  end

  defp coverage_supported?(packet, value) do
    (not Enum.any?(packet.rows, fn {_, row} -> row.kind == :gap end) or
       "incomplete_coverage" in value["uncertainty"]) and
      (not mixed?(packet) or "mixed_timelines" in value["uncertainty"])
  end

  defp observed_outcome?(outcome), do: outcome in ~w(observed_success observed_failure)

  defp preceding_operation?(row, response) do
    row.origin == response.origin and row.recording == response.recording and
      row[:subject] == response[:subject] and row[:story] == response[:story] and
      row.seq < response.seq
  end
end
