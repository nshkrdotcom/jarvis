defmodule Jarvis.Journal.Context do
  @moduledoc "Measured discovery, bounded durable demand and episode revisions."
  import Jarvis.Journal.SQL
  import Jarvis.Journal.Evidence
  alias Jarvis.Core.WorkingContext

  def discover(p, scope, grants, recorded) do
    span = Jarvis.Journal.Telemetry.start(p, :discovery_progress)
    result = scan(p, scope, grants, recorded)
    Jarvis.Journal.Telemetry.stop(span, result)
    result
  end

  @doc "Cheap durable frontier check for recovery of missed notifications."
  def pending?(p, scope) do
    snapshot(p.db, fn ->
      fence!(p, scope)
      query(p.db, "discovery_pending", [scope]) == [[1]]
    end)
  end

  defp scan(p, scope, grants, recorded) do
    Jarvis.Journal.Budget.routine(p, fn ->
      fence!(p, scope)
      {wanted, scanned} = extraction_position(p.db, scope)

      rows =
        if scanned < wanted, do: query(p.db, "extract_scan", [scope, scanned, wanted]), else: []

      # Recorder boundaries advance the cursor and remain on the timeline.
      # They cannot replace an action in current work or form an episode.
      fresh =
        for [ord | _] = row <- rows,
            interpretation_ready?(p, scope, row, grants),
            query(p.db, "measured_exists", [scope, ord]) == [],
            do: row

      compatible = fn older, newer -> compatible?(p, scope, grants, older, newer) end

      # Canonical originals already supply the owner's deterministic measurement.
      # Persist only demand for an actual authorized model route; seal one manifest.
      enqueue_demand(fresh, p, scope)
      eligible = length(fresh)

      through =
        scan_progress(scanned, wanted, rows)

      if through > scanned, do: write(p.db, "extract_advance", [through, scope, scanned, through])
      # Seal from the durable demand, never from the current extraction page.
      pending = query(p.db, "demand_rows", [scope])
      group = WorkingContext.demand_group(pending, compatible)

      sealed =
        if WorkingContext.seal_demand?(group, pending, through == wanted, recorded) do
          if Enum.all?(group, &interpretation_ready?(p, scope, &1, grants)),
            do: seal(p, scope, group, grants, recorded)

          remove_demand(group, p, scope)
          length(group)
        else
          0
        end

      [[remaining]] = query(p.db, "demand_count", [scope])

      %{
        scanned: through,
        wanted: wanted,
        count: length(rows),
        collecting: remaining,
        eligible: eligible,
        excluded: length(rows) - eligible,
        sealed: sealed
      }
    end)
  end

  # The first retained original creates the cursor in its admission transaction.
  # An armed but empty scope (including a stream with only gaps) is already current.
  defp extraction_position(db, scope) do
    case query(db, "extract_cursor", [scope]) do
      [] -> {0, 0}
      [[wanted, scanned]] -> {wanted, scanned}
    end
  end

  defp compatible?(p, scope, grants, older, newer) do
    Enum.at(older, 3) == Enum.at(newer, 3) and Enum.at(older, 4) == Enum.at(newer, 4) and
      Enum.at(older, 7) == Enum.at(newer, 7) and
      descriptor(p, scope, older, grants, "extract") ==
        descriptor(p, scope, newer, grants, "extract") and
      descriptor(p, scope, older, grants, "interpret") ==
        descriptor(p, scope, newer, grants, "interpret") and
      not gap_between?(p, scope, older, newer)
  end

  defp gap_between?(p, scope, older, newer) do
    query(p.db, "episode_gaps", [
      scope,
      Enum.at(newer, 3),
      Enum.at(newer, 5) + 1,
      Enum.at(older, 5),
      Enum.at(older, 1),
      Enum.at(newer, 1)
    ]) != []
  end

  defp seal(p, scope, rows, grants, recorded) do
    [ord, id, _, _, _, occurred, _, resource] = row = List.last(rows)
    primary = Enum.map(rows, &Enum.at(&1, 1))
    first = hd(hd(rows))
    {candidates, gap?} = episode_candidates(p, scope, row, grants, resource, occurred, ord)
    episode = WorkingContext.episode(row, candidates, false)
    episode = if gap?, do: Map.put(episode, "coverage", "partial"), else: episode
    members = Enum.uniq(primary ++ episode["members"])
    {episode_id, episode} = episode_version(p, scope, episode, members, occurred, recorded)

    feature_rows =
      Enum.uniq_by(rows ++ candidates, &Enum.at(&1, 1))
      |> Enum.filter(&(Enum.at(&1, 1) in members))
      |> Enum.sort_by(&{Enum.at(&1, 5), hd(&1)})

    body =
      WorkingContext.measured(row, read_fields(p, scope, id))
      |> Map.merge(%{
        "episode" => episode_id,
        "episode_identity" => episode["identity"],
        "primary" => primary,
        "coverage" => episode["coverage"],
        "features" => WorkingContext.features(feature_rows)
      })

    manifest =
      derived(p.db, scope, "context.measured", "derived", occurred, recorded, body, [
        episode_id | members
      ])

    create_unit(p, scope, manifest, rows, first, ord, {"pending", "eligible"})
    query(p.db, "measured_head", [scope, manifest, ord])
  end

  defp interpretation_ready?(p, scope, row, grants) do
    case descriptor(p, scope, row, grants, "interpret") do
      {d, grant} -> interpretation_route?(d, grant)
      nil -> false
    end
  end

  # Reuse a stable identity only through actual member overlap. Different
  # possible prior episodes remain an unresolved association, never a merge.
  # Each revision is an immutable artifact with exact membership lineage.
  defp episode_version(p, scope, body, members, occurred, recorded) do
    identities =
      members
      |> Enum.flat_map(fn member -> query(p.db, "episode_versions", [scope, member]) end)
      |> List.flatten()
      |> Enum.uniq()
      |> Enum.sort()

    {identity, body} =
      case identities do
        [identity] ->
          {identity, body}

        [] ->
          {id(), body}

        _ ->
          {digest(["unresolved-episode", scope, identities]),
           Map.merge(body, %{"coverage" => "partial", "association" => "unresolved"})}
      end

    body = Map.merge(body, %{"identity" => identity, "members" => members})

    prior =
      case query(p.db, "episode_latest", [scope, identity]) do
        [[artifact]] ->
          verify_episode(p, scope, artifact, body)

        _ ->
          nil
      end

    if prior do
      {prior, body}
    else
      artifact = derived(p.db, scope, "episode", "derived", occurred, recorded, body, members)
      write(p.db, "episode_version", [scope, identity, artifact])
      write(p.db, "episode_resource", [scope, body["resource"], artifact])
      {artifact, body}
    end
  end

  defp remove_demand(group, p, scope) do
    for row <- group, do: write(p.db, "demand_remove", [scope, hd(row)])
  end

  defp record_members(rows, p, scope, unit, state) do
    for [member_ord, member | _] <- rows,
        do: write(p.db, "unit_member_create", [scope, unit, member_ord, member, state])
  end

  defp verify_episode(p, scope, artifact, body) do
    case verified_part(p.db, scope, artifact, "body") do
      %{bytes: bytes} -> if JSON.decode!(bytes) == body, do: artifact
      _ -> nil
    end
  end

  defp scan_progress(scanned, wanted, rows) do
    cond do
      scanned >= wanted -> scanned
      length(rows) < 8 -> wanted
      true -> hd(List.last(rows))
    end
  end

  defp enqueue_demand(rows, p, scope) do
    for [member_ord, member | _] <- rows,
        do: write(p.db, "demand_create", [scope, member_ord, member])
  end

  defp read_fields(p, scope, id) do
    case verified_part(p.db, scope, id, "fields") do
      nil ->
        %{}

      %{bytes: bytes} ->
        case JSON.decode(bytes) do
          {:ok, value} when is_map(value) -> value
          _ -> fail(:integrity)
        end
    end
  end

  defp episode_candidates(p, scope, row, grants, resource, occurred, ord) do
    case WorkingContext.interval(occurred) do
      nil ->
        {[row], true}

      {from, until} ->
        raw =
          (query(p.db, "episode_candidates", [scope, resource, from, occurred, ord]) ++
             query(p.db, "episode_candidates", [scope, resource, occurred, until - 1, ord]))
          |> Enum.uniq_by(&Enum.at(&1, 1))

        eligible =
          Enum.filter(
            raw,
            &interpretation_ready?(p, scope, &1, grants)
          )

        # A gap is a boundary between two actual source observations, not
        # an everlasting scope-wide veto. Unknown cross-source association
        # stays unresolved rather than claiming continuity.
        {joined, boundary?} =
          WorkingContext.segment(row, eligible, fn older, newer ->
            gap_between?(p, scope, older, newer)
          end)

        {joined, boundary? or length(raw) != length(eligible) or length(raw) >= 17}
    end
  end

  defp create_unit(p, scope, manifest, rows, first, ord, {state, reason}) do
    [[unit]] = query(p.db, "artifact_ord", [scope, manifest])
    write(p.db, "unit_create", [scope, unit, first, ord, length(rows), manifest, state, reason])
    record_members(rows, p, scope, unit, state)
  end
end
