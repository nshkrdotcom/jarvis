defmodule Jarvis.Journal do
  @moduledoc """
  Transactional journal services on the profile-local Ecto repository.
  Creation is separate from ordinary open; Gate owns boot and writer fences.
  """
  alias Jarvis.Contracts.{Canonical, EvidenceIdentity, RetainedReceipt}
  alias Jarvis.Contracts.EvidenceIdentity.Gap
  alias Jarvis.Core.SourceItem
  alias Jarvis.Journal.Budget

  import Jarvis.Journal.SQL,
    only: [transaction: 2, snapshot: 2, query: 3, write: 3, fail: 1, part: 7]

  def initialize(%{db: db} = p) do
    transaction(db, fn ->
      write(db, "profile", [p.profile, p.store, p.guard, p.digest])
      streams = streams(p) |> Map.values()

      for scope <- streams |> Enum.map(&elem(&1.stream, 0)) |> Enum.uniq(),
          do: write(db, "scope", [scope])

      streams
      |> Enum.group_by(fn %{stream: {scope, source, _}} -> {scope, source} end)
      |> Enum.each(&install_binding(db, &1))

      for descriptor <- streams, do: write(db, "stream", Tuple.to_list(descriptor.stream))
      Jarvis.Journal.Retention.install(db, streams)
      :created
    end)
  end

  defp install_binding(db, {{scope, source}, [first | _] = streams}) do
    unless Enum.all?(streams, &valid_binding?(&1, first)), do: fail(:binding_conflict)
    write(db, "binding", [scope, source, first.adapter, first.locator, first.rules])
  end

  defp valid_binding?(
         %{adapter: adapter, locator: locator, rules: rules, representation: rep, policy_rev: 1},
         %{adapter: adapter, locator: locator, rules: rules}
       ) do
    case JSON.decode(rules) do
      {:ok, decoded} ->
        SourceItem.representation?(adapter, rep) and SourceItem.rules?(decoded, locator, adapter)

      _ ->
        false
    end
  end

  defp valid_binding?(_, _), do: false

  @doc "One connection and boot fence, distinct configured stream descriptors."
  def streams(p) do
    primary = Map.drop(p, [:additional_streams])
    entries = [primary | Enum.map(Map.get(p, :additional_streams, []), &Map.merge(primary, &1))]
    indexed = Map.new(entries, &{&1.stream, &1})
    if map_size(indexed) != length(entries), do: fail(:binding_conflict)
    indexed
  end

  def selection(p) do
    snapshot(p.db, fn ->
      case query(p.db, "selection", [p.profile, p.store, p.guard]) do
        [[revision, digest]] -> %{revision: revision, digest: digest}
        _ -> fail(:recovery_required)
      end
    end)
  end

  @doc "Commit a verified immutable selection under exclusive disarmed ownership."
  def activate(p, id, <<_::256>> = owner, <<_::256>> = digest, time)
      when is_binary(id) and byte_size(id) in 1..128 and is_integer(time) do
    transaction(p.db, fn ->
      {:ok, encoded} =
        Canonical.encode([p.profile, p.store, p.revision, {:bytes, p.digest}, {:bytes, digest}])

      command = [id, owner, :crypto.hash(:sha256, encoded)]
      result = Integer.to_string(p.revision + 1)

      case query(p.db, "result", command) do
        [[^result]] ->
          %{status: :replayed, revision: p.revision + 1}

        [] ->
          select_settings!(p, digest)
          write(p.db, "command", command ++ [result, time])
          %{status: :activated, revision: p.revision + 1}

        _ ->
          fail(:conflict)
      end
    end)
  end

  def activate(_, _, _, _, _), do: {:error, :invalid_settings}

  defp select_settings!(p, digest) do
    args = [digest, p.profile, p.store, p.guard, p.revision, p.digest]
    unless query(p.db, "activate", args) == [[p.revision + 1]], do: fail(:conflict)
  end

  def boot(%{db: db} = p) do
    transaction(db, fn ->
      case query(db, "boot", [p.profile, p.store, p.guard, p.revision, p.digest]) do
        [[epoch]] ->
          query(db, "boot_attempts", [System.system_time(:microsecond)])
          query(db, "boot_active", [])
          epochs = scope_epochs(db)

          rest =
            Enum.map(
              Map.get(p, :additional_streams, []),
              &Map.put(&1, :scope_epoch, Map.fetch!(epochs, elem(&1.stream, 0)))
            )

          p
          |> Map.put(:gate_epoch, epoch)
          |> Map.put(:diagnostics, Jarvis.Journal.Telemetry.identity())
          |> Map.put(:scope_epoch, Map.fetch!(epochs, elem(p.stream, 0)))
          |> Map.put(:additional_streams, rest)

        _ ->
          fail(:recovery_required)
      end
    end)
  end

  def execution_uncertainty(p) do
    status =
      case snapshot(p.db, fn -> query(p.db, "unknown_attempts", []) end) do
        {:ok, [[0]]} -> :clear
        {:ok, [[1]]} -> :pending_execution
        _ -> :unavailable
      end

    Jarvis.Diagnostics.emit(:profile_gate, %{
      component: :gate,
      stage: :execution_fence,
      status: status
    })

    status != :clear
  end

  def arm(p) do
    with :ok <- Budget.verify_reserve(p) do
      transaction(p.db, fn ->
        write(p.db, "mode", ["ready", p.gate_epoch])
        Budget.baseline!(p)
      end)
    end
  end

  @doc "Persist the local stop and writer invalidation in one transaction."
  def disarm(p, generations) when is_map(generations) do
    transaction(p.db, fn ->
      write(p.db, "mode", ["disarmed", p.gate_epoch])

      for {stream, generation} <- generations do
        require_stream(p, stream)
        write(p.db, "handoff", Tuple.to_list(stream) ++ [generation, p.gate_epoch, p.store])
      end

      :ok
    end)
  end

  def handoff(p) do
    transaction(p.db, fn ->
      [gen, seq, checkpoint, _] = assert_stream!(p)
      write(p.db, "handoff", Tuple.to_list(p.stream) ++ [gen, p.gate_epoch, p.store])
      %{generation: gen + 1, next_seq: seq, checkpoint: checkpoint}
    end)
  end

  def close_writer(p, generation) do
    transaction(p.db, fn ->
      write(p.db, "handoff", Tuple.to_list(p.stream) ++ [generation, p.gate_epoch, p.store])
    end)
  end

  def assert_stream!(p), do: stream_fence!(p, "fence")

  def assert_read_stream!(%{read_mode: :saved} = p) do
    unless SourceItem.allowed?(p, "saved_read") and SourceItem.allowed?(p, "owner_display"),
      do: fail(:denied)

    stream_fence!(p, "saved_fence")
  end

  def assert_read_stream!(p), do: assert_stream!(p)

  defp stream_fence!(p, name) do
    args =
      Tuple.to_list(p.stream) ++
        [
          p.adapter,
          p.locator,
          p.rules,
          p.policy_rev,
          p.scope_epoch,
          p.store,
          p.gate_epoch
        ]

    case query(p.db, name, args) do
      [row] -> row
      _ -> fail(:stale_authority)
    end
  end

  @max_seq 9_223_372_036_854_775_807

  @doc "Admit one sealed, ordered batch under the current writer and read deadline."
  def admit(p, generation, first, previous, following, items, recorded_us, deadline) do
    span = Jarvis.Journal.Telemetry.start(p, :admission)
    reserve = Budget.verify_reserve(p)

    result =
      transaction(p.db, fn ->
        {scope, source, stream} = p.stream
        [current, next, cursor, retired] = assert_stream!(p)
        if generation != current, do: fail(:stale_writer)

        require_admission(p)

        check_deadline(deadline)
        validate_batch(first, previous, following, items)
        {plan, last} = plan_batch(p, first, items)

        {:ok, digest} =
          EvidenceIdentity.batch(
            scope,
            source,
            stream,
            first,
            Enum.map(plan, & &1.identity.digest),
            previous,
            following
          )

        key = [scope, source, stream, first]

        result =
          cond do
            last <= retired ->
              retired_result(first, last, next, cursor, :compacted_prefix)

            first <= retired ->
              fail(:replay_conflict)

            first < next ->
              replay(p.db, key, last, digest, next, cursor)

            first != next or previous != cursor ->
              fail(:cursor_conflict)

            reserve != :ok ->
              fail(:capacity)

            true ->
              Budget.check!(p)
              dispositions = Enum.map(plan, &admit_entry(p, &1, recorded_us))

              # A retired member intentionally destroys exact replay proof for the
              # entire sealed range, not just that position.
              ack_digest =
                acknowledgement_digest(dispositions, digest)

              write(p.db, "ack", key ++ [last, ack_digest])

              write(p.db, "advance", [
                last + 1,
                following,
                scope,
                source,
                stream,
                generation,
                first,
                previous
              ])

              Budget.check!(p)
              batch_result(first, last, last + 1, following, dispositions)
          end

        check_deadline(deadline)
        {result, first < next}
      end)

    Jarvis.Journal.Telemetry.stop(span, result)

    acknowledge(result, p)
  end

  defp acknowledge({:ok, {receipt, replay}}, p) do
    # Only newly retained originals or gaps can change discovery. Replayed
    # receipts and duplicate-only pages do not advance the wanted frontier.
    # Lost notifications are still repaired by the existing durable queue.
    if not replay and Enum.any?(receipt.dispositions, &(&1.status in [:accepted, :gap])) do
      Jarvis.WorkQueue.notify(p, elem(p.stream, 0))
    end

    {:ok, receipt}
  end

  defp acknowledge(error, _), do: error

  defp check_deadline(deadline) do
    unless is_integer(deadline) and System.monotonic_time(:millisecond) < deadline,
      do: fail(:expired)
  end

  defp validate_batch(first, previous, following, items) do
    unless is_list(items) and length(items) in 1..32 and is_integer(first) and
             first > 0 and first <= @max_seq - length(items) and valid_cursor?(following) and
             (is_nil(previous) or valid_cursor?(previous)),
           do: fail(:invalid_batch)

    :ok
  end

  defp valid_cursor?(value), do: is_binary(value) and byte_size(value) <= 4096

  defp plan_batch(p, first, items) do
    {scope, source, stream} = p.stream

    {plan, next} =
      Enum.map_reduce(items, first, fn item, seq ->
        {identity, width} =
          case item do
            %Gap{} ->
              gap_identity(scope, source, stream, seq, item)

            _ ->
              validate_source_item(item, p)

              original_identity(p, scope, source, item)
          end

        if seq > @max_seq - width, do: fail(:invalid_batch)
        {%{item: item, identity: identity, seq: seq, last: seq + width - 1}, seq + width}
      end)

    {plan, next - 1}
  end

  defp admit_entry(p, %{item: %Gap{} = gap, identity: identity, seq: seq, last: last}, _) do
    key = Tuple.to_list(p.stream) ++ [seq]
    write(p.db, "receipt", key ++ [last, identity.digest, nil, "gap"])

    write(
      p.db,
      "gap",
      key ++ [gap.start_us, gap.end_us, gap.reason, JSON.encode!(%{"count" => gap.count})]
    )

    %{seq: seq, end_seq: last, status: :gap, artifact: nil, reason: gap.reason}
  end

  defp admit_entry(p, %{item: item, identity: identity, seq: seq, last: last}, recorded_us) do
    {status, id} = insert(p, identity, item, recorded_us)
    record_receipt(p.db, Tuple.to_list(p.stream) ++ [seq], status, id, identity.digest)
    %{seq: seq, end_seq: last, status: status, artifact: id}
  end

  defp record_receipt(db, [_, _, _, seq] = key, status, id, item_digest) do
    retired? = status == :retired

    receipt = [
      seq,
      unless(retired?, do: item_digest),
      id,
      if(retired?, do: "retired", else: "accepted")
    ]

    write(db, "receipt", key ++ receipt)
    if status == :duplicate, do: write(db, "duplicate", key)
  end

  defp batch_result(first, last, next, checkpoint, dispositions) do
    %RetainedReceipt{
      frontier_checkpoint: checkpoint,
      status: :committed,
      first_seq: first,
      end_seq: last,
      next_seq: next,
      dispositions: dispositions
    }
  end

  defp retired_result(first, last, next, checkpoint, reason) do
    %RetainedReceipt{
      status: :retired,
      first_seq: first,
      end_seq: last,
      next_seq: next,
      frontier_checkpoint: checkpoint,
      retirement: reason,
      dispositions: []
    }
  end

  defp replay(db, key, last, digest, next, checkpoint) do
    first = List.last(key)

    case query(db, "replay", key) do
      [[^last, nil]] ->
        retired_result(first, last, next, checkpoint, :withdrawn)

      [[^last, ^digest]] ->
        [scope, source, stream, _] = key
        rows = query(db, "replay_positions", [scope, source, stream, first, last])
        {dispositions, following} = Enum.map_reduce(rows, first, &replay_position/2)
        if following != last + 1, do: fail(:integrity)
        batch_result(first, last, next, checkpoint, dispositions)

      [] ->
        if query(db, "restore_loss_cover", key ++ [last]) == [[1]],
          do: retired_result(first, last, next, checkpoint, :restore_loss),
          else: fail(:replay_conflict)

      _ ->
        fail(:replay_conflict)
    end
  end

  defp replay_position([seq, seq, "accepted", id, duplicate, nil], seq) when is_binary(id) do
    {%{
       seq: seq,
       end_seq: seq,
       status: if(duplicate, do: :duplicate, else: :accepted),
       artifact: id
     }, seq + 1}
  end

  defp replay_position([seq, last, "gap", nil, nil, reason], seq)
       when is_integer(last) and last >= seq and is_binary(reason) do
    {%{seq: seq, end_seq: last, status: :gap, artifact: nil, reason: reason}, last + 1}
  end

  defp replay_position(_, _), do: fail(:integrity)

  defp insert(p, identity, item, recorded_us) do
    {scope, source, _} = p.stream
    key = [scope, source, identity.native_key, identity.native_rev]
    digest = identity.digest

    blocked =
      Enum.any?(item.origins, fn [domain, first, last, occurrence, from, until] ->
        opaque =
          case occurrence do
            {:bytes, bytes} -> bytes
            nil -> nil
          end

        query(p.db, "blocked", key ++ [scope, source, domain, last, first, opaque, until, from]) !=
          []
      end)

    case blocked do
      false ->
        case query(p.db, "existing", key) do
          [[id, ^digest]] ->
            {:duplicate, id}

          [] ->
            insert_artifact(p, identity, item, recorded_us)

          _ ->
            fail(:identity_conflict)
        end

      _ ->
        {:retired, nil}
    end
  end

  defp insert_artifact(p, identity, item, recorded_us) do
    {scope, source, _} = p.stream
    digest = identity.digest
    id = Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)

    write(p.db, "artifact", [
      scope,
      id,
      item.kind,
      item.schema,
      item.representation,
      item.occurred_us,
      recorded_us,
      source,
      identity.native_key,
      identity.native_rev,
      digest
    ])

    {:ok, metadata} =
      Canonical.encode([
        item.upstream_key,
        item.upstream_rev,
        item.representation,
        item.resource,
        item.origins,
        item.time_basis,
        item.uncertainty_us
      ])

    part(p.db, scope, id, "metadata", "application/octet-stream", "bytes", metadata)

    unless item.fields == %{} do
      bytes = JSON.encode!(item.fields)
      part(p.db, scope, id, "fields", "application/json", "structured", bytes)
      if allowed_index?(p), do: write(p.db, "index_fields", [scope, id, bytes])
    end

    for entry <- item.parts do
      Jarvis.Journal.SQL.part(
        p.db,
        scope,
        id,
        entry.key,
        entry.media,
        entry.fidelity,
        entry.bytes,
        entry.extent
      )

      index_part(entry, p, scope, id)
    end

    for [domain, first, last, occurrence, from, until] <- item.origins do
      opaque =
        case occurrence do
          {:bytes, bytes} -> bytes
          nil -> nil
        end

      write(p.db, "origin", [scope, id, source, domain, first, last, opaque, from, until])
    end

    write(p.db, "resource", [scope, item.resource, id])
    Jarvis.Journal.Retention.record(p, scope, id, recorded_us)
    write(p.db, "want_extract", [scope, id])
    {:accepted, id}
  end

  def history(p), do: originals(p, "history", [])

  def search(p, text) when is_binary(text) and byte_size(text) in 1..256 do
    with true <- String.valid?(text),
         true <- allowed_index?(p),
         tokens when length(tokens) in 1..8 <- String.split(text),
         true <- Enum.all?(tokens, &Regex.match?(~r/\A[\p{L}\p{N}]{1,48}\z/u, &1)) do
      expression = Enum.map_join(tokens, " AND ", fn word -> "\"" <> word <> "\"" end)
      originals(p, "search", [expression])
    else
      _ -> {:error, :invalid_search}
    end
  end

  def search(_, _), do: {:error, :invalid_search}

  defp allowed_index?(p), do: SourceItem.allowed?(p, "index")

  defp originals(p, name, args) do
    {scope, source, _} = p.stream
    p = Jarvis.Journal.Retention.sample(p, scope)

    snapshot(p.db, fn ->
      assert_read_stream!(p)
      unless SourceItem.allowed?(p, "owner_display"), do: fail(:denied)

      query(
        p.db,
        name,
        args ++
          [scope, p.locator, source] ++ if(name == "history", do: [p.representation], else: [])
      )
      |> Enum.filter(fn [id | _] -> Jarvis.Journal.Retention.visible?(p, scope, id) end)
      |> Enum.map(&verified_original/1)
    end)
  end

  defp verified_original([id, occurred, recorded, bytes, digest]) do
    unless :crypto.hash(:sha256, bytes) == digest, do: fail(:integrity)
    %{id: id, occurred_us: occurred, recorded_us: recorded, text: bytes}
  end

  defp scope_epochs(db) do
    Map.new(query(db, "scope_epochs", []), fn [scope, value] -> {scope, value} end)
  end

  defp require_stream(p, stream) do
    unless Map.has_key?(streams(p), stream), do: fail(:stale_authority)
  end

  defp acknowledgement_digest(dispositions, digest) do
    if Enum.any?(dispositions, &(&1.status == :retired)), do: nil, else: digest
  end

  defp original_identity(p, scope, source, item) do
    case EvidenceIdentity.item(p.secret, scope, source, item) do
      {:ok, identity} -> {identity, 1}
      _ -> fail(:invalid_item)
    end
  end

  defp index_part(entry, p, scope, id) do
    if entry.key in ["text", "fields"] and entry.fidelity == "source_text" and allowed_index?(p),
      do:
        write(p.db, if(entry.key == "text", do: "index_text", else: "index_fields"), [
          scope,
          id,
          entry.bytes
        ])
  end

  defp require_admission(p) do
    unless SourceItem.allowed?(p, "capture") and SourceItem.allowed?(p, "retain"),
      do: fail(:denied)
  end

  defp validate_source_item(item, p) do
    unless SourceItem.valid?(item, p), do: fail(:invalid_item)
  end

  defp gap_identity(scope, source, stream, seq, item) do
    case EvidenceIdentity.gap(scope, source, stream, seq, item) do
      {:ok, identity} -> {identity, identity.width}
      _ -> fail(:invalid_gap)
    end
  end
end
