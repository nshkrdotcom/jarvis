defmodule Jarvis.Journal.Evidence do
  @moduledoc "Scope fences, exact original resolution and shared lineage authority."
  import Jarvis.Journal.SQL
  alias Jarvis.{Journal, Core.SourceItem}
  alias Jarvis.Cognition.Route

  def scopes(p),
    do:
      Journal.streams(p)
      |> Map.values()
      |> Enum.map(&elem(&1.stream, 0))
      |> Enum.uniq()
      |> Enum.sort()

  def interpretation_enabled?(p, grants, scope \\ nil) do
    Enum.any?(Journal.streams(p), fn {{s, _, _} = key, d} ->
      (is_nil(scope) or scope == s) and interpretation_route?(d, grants[key])
    end)
  end

  def interpretation_route?(
        d,
        %{interpret: %{route: %Route{mode: mode, structured?: true}}} = grant
      )
      when mode in [:local, :test],
      do: stream_allowed?(d, grant, "extract") and stream_allowed?(d, grant, "interpret")

  def interpretation_route?(_, _), do: false

  def authorized?(p, scope, id, grants, purpose) do
    originals = query(p.db, "lineage_originals", [scope, id, scope, scope])

    originals != [] and length(originals) <= 64 and
      Enum.all?(originals, fn row ->
        case descriptor(p, scope, row, grants, purpose) do
          {_, g} ->
            g[:owner_display] == true and
              (purpose != "answer" or g[:answer] == true)

          _ ->
            false
        end
      end)
  end

  def visible(_, _, nil, _), do: nil

  def visible(p, scope, id, grants) do
    if visible?(p, scope, id, grants) do
      with %{bytes: bytes} <- verified_part(p.db, scope, id, "body"),
           {:ok, value} <- JSON.decode(bytes) do
        value
      else
        _ -> fail(:integrity)
      end
    end
  end

  def visible?(_, _, nil, _), do: false

  def visible?(p, scope, id, grants) do
    originals = query(p.db, "lineage_originals", [scope, id, scope, scope])

    originals != [] and length(originals) <= 64 and
      Enum.all?(originals, &descriptor(p, scope, &1, grants, "owner_display"))
  end

  def descriptor(
        p,
        scope,
        [_, _, _, source, representation, _, _, resource] = row,
        grants,
        purpose
      ) do
    Enum.find_value(Journal.streams(p), fn {{s, src, _} = stream, d} ->
      g = grants[stream]

      if matches_stream?(s, scope, src, source, representation, d, resource) and
           stream_allowed?(d, g, purpose) and
           Jarvis.Journal.Retention.visible?(p, scope, Enum.at(row, 1)) do
        Journal.assert_read_stream!(d)
        {d, g}
      end
    end)
  end

  # Search is a derived query capability, not an additional persisted purpose.
  def stream_allowed?(d, grant, "search"),
    do: stream_allowed?(d, grant, "answer") and SourceItem.allowed?(d, "index")

  def stream_allowed?(d, %{retain: true} = grant, purpose) do
    grant?(grant, purpose) and SourceItem.allowed?(d, purpose) and
      (purpose != "answer" or SourceItem.allowed?(d, "owner_display")) and
      (d[:read_mode] != :saved or
         (grant[:saved_read] == true and SourceItem.allowed?(d, "saved_read")))
  end

  def stream_allowed?(_, _, _), do: false

  defp grant?(g, "interpret"), do: g[:interpret_granted] == true or is_map(g[:interpret])
  defp grant?(g, "extract"), do: g[:extract] == true
  defp grant?(g, "owner_display"), do: g[:owner_display] == true
  defp grant?(g, "answer"), do: g[:answer] == true and g[:owner_display] == true
  defp grant?(_, _), do: false

  def scope_descriptor!(p, scope) do
    Enum.find(Map.values(Journal.streams(p)), &(elem(&1.stream, 0) == scope)) || fail(:denied)
  end

  def stopped_basis!(p) do
    identity = [p.profile, p.store, p.revision, p.guard, p.digest]

    case query(p.db, "stopped_basis", identity) do
      [[epoch, cut]] -> %{identity: identity, epoch: epoch, cut: cut}
      [] -> fail(:denied)
    end
  end

  def fence!(p, scope) do
    d = scope_descriptor!(p, scope)
    name = if Map.get(p, :read_mode) == :saved, do: "saved_scope_fence", else: "scope_fence"

    unless query(p.db, name, [scope, d.scope_epoch, p.store, p.gate_epoch, p.revision]) == [
             [d.scope_epoch, p.revision]
           ],
           do: fail(:stale_authority)

    :ok
  end

  def derived(db, scope, kind, origin, occurred, recorded, body, inputs) do
    id = id()
    bytes = JSON.encode!(body)

    write(db, "derived_artifact", [
      scope,
      id,
      kind,
      origin,
      occurred,
      recorded,
      :crypto.hash(:sha256, bytes)
    ])

    part(db, scope, id, "body", "application/json", "derived", bytes)
    for original <- Enum.uniq(inputs), do: write(db, "input_edge", [scope, id, original])
    id
  end

  def verified_part(db, scope, id, key) do
    case query(db, "artifact_part", [scope, id, key]) do
      [[bytes, digest, media, fidelity, extent]] ->
        unless :crypto.hash(:sha256, bytes) == digest, do: fail(:integrity)

        %{
          bytes: bytes,
          media: media,
          fidelity: fidelity,
          source_extent: if(extent, do: JSON.decode!(extent))
        }

      [] ->
        nil

      _ ->
        fail(:integrity)
    end
  end

  def verified_excerpt(db, scope, id, key, [lo, hi])
      when is_integer(lo) and is_integer(hi) and lo >= 0 and hi > lo do
    with %{bytes: bytes, fidelity: fidelity} = part <- verified_part(db, scope, id, key),
         true <- fidelity in ["source_text", "structured"] and hi <= byte_size(bytes),
         slice = binary_part(bytes, lo, hi - lo),
         true <- String.valid?(slice) do
      Map.merge(part, %{bytes: slice, full_bytes: byte_size(bytes)})
    else
      _ -> nil
    end
  end

  def verified_excerpt(_, _, _, _, _), do: nil

  def route_fingerprint(route), do: digest(Route.public(route))

  def digest(value),
    do:
      Base.encode16(:crypto.hash(:sha256, :erlang.term_to_binary(value, [:deterministic])),
        case: :lower
      )

  def id, do: Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)

  defp matches_stream?(s, scope, src, source, representation, d, resource) do
    s == scope and src == source and
      SourceItem.resource_allowed?(representation, d.locator, resource) and
      d.representation == representation
  end
end
