defmodule Jarvis.Journal.Memory do
  @moduledoc "Bounded immutable memory segments. Remote content is never the authority."
  import Jarvis.Journal.SQL
  alias Jarvis.Journal.{Budget, Evidence, Query, Retention}
  @max_segments 32

  def selectable?(%{"field" => "resource", "basis" => "owner_declared", "support" => [_]}),
    do: true

  def selectable?(%{"field" => field, "support" => [_ | _]}),
    do: field in ~w(objective blocker activity significance disposition)

  def selectable?(_), do: false

  # Select an exact supported claim, not the complete transient task body.
  # A finite input remains finite. Projection cannot extend its lifetime.
  def select(p, scope, grants, task, revision, claim, recorded) do
    p = Retention.sample(p, scope)

    result =
      Budget.routine(p, fn ->
        Evidence.fence!(p, scope)
        field = selected_field(p.db, scope, task, revision, claim)

        unless Evidence.authorized?(p, scope, revision, grants, "owner_display") and
                 Evidence.authorized?(p, scope, claim, grants, "project"),
               do: fail(:denied)

        selection = task <> ":" <> field

        case query(p.db, "memory_selection", [scope, selection]) do
          [[_, _, ^claim]] ->
            :replayed

          old ->
            withdraw_selection(old, p, scope, selection)

            [[next]] = query(p.db, "memory_next_revision", [scope, selection])
            originals = query(p.db, "lineage_originals", [scope, claim, scope, scope])

            durable = durable_originals?(originals, p, scope)

            id =
              Evidence.derived(
                p.db,
                scope,
                "memory.selection",
                "derived",
                recorded,
                recorded,
                %{
                  "schema" => 1,
                  "task" => task,
                  "claim" => claim,
                  "field" => field,
                  "basis" => "owner_selected",
                  "lifetime" => if(durable, do: "durable_support", else: "finite_support"),
                  "content" => selected_content!(p.db, scope, claim)
                },
                [claim]
              )

            [[ord]] = query(p.db, "artifact_ord", [scope, id])
            write(p.db, "memory_select", [scope, selection, next, id, claim, ord])
            %{selection: id, revision: next}
        end
      end)

    if match?({:ok, _}, result), do: Jarvis.WorkQueue.notify(p, scope)
    result
  end

  defp selected_content!(db, scope, id) do
    %{bytes: bytes} = Evidence.verified_part(db, scope, id, "body")
    knowledge = JSON.decode!(bytes)
    unless selectable?(knowledge), do: fail(:ineligible_knowledge)
    projection(db, scope, knowledge)
  end

  defp projection(db, scope, %{"field" => "resource", "support" => [support]} = claim) do
    %{"original" => id, "part" => part, "extent" => extent} = support

    case Evidence.verified_excerpt(db, scope, id, part, extent) do
      %{bytes: passage} when byte_size(passage) <= 2048 ->
        "The owner linked " <>
          JSON.encode!(claim["value"]) <>
          " to this task. The selected passage reads " <> JSON.encode!(passage)

      _ ->
        fail(:integrity)
    end
  end

  defp projection(_, _, %{"field" => field, "value" => value}) do
    "The inferred task " <> field <> " was recorded as " <> JSON.encode!(value)
  end

  defp selected_field(db, scope, task, revision, claim) do
    unless match?([[_, ^revision]], query(db, "task_selected_revision", [scope, task])),
      do: fail(:stale_revision)

    case query(db, "task_claim_selected", [scope, task, claim]) do
      [[field, ^claim]] -> field
      [] -> fail(:stale_claim)
    end
  end

  # Allocate a bounded immutable segment of eligible documents. The actual feed UUID
  # and document ID are persisted before the worker can perform a side effect.
  def prepare(p, scope, grants, config) do
    p = Retention.sample(p, scope)
    reserve = Budget.verify_reserve(p)

    transaction(p.db, fn ->
      Evidence.fence!(p, scope)
      fingerprint = config.fingerprint

      case query(p.db, "memory_retire", [scope, fingerprint]) do
        [[generation]] ->
          %{action: :retire, scope: scope, generation: generation}

        [] when reserve != :ok ->
          fail(:capacity)

        [] ->
          job = pending_job(p, scope, grants, fingerprint)
          Budget.check!(p)
          job
      end
    end)
  end

  defp job(p, scope, grants, [generation, seq, selection, artifact, document, operation, state]) do
    if Evidence.authorized?(p, scope, artifact, grants, "project") do
      # Freeze the exact external text at selection. Local identifiers, access
      # metadata and support edges do not belong in a model's document.
      %{bytes: body} = Evidence.verified_part(p.db, scope, artifact, "body")
      %{"content" => bytes} = JSON.decode!(body)
      if byte_size(bytes) > 16_384, do: fail(:capacity)
      write(p.db, "memory_issue", [scope, generation, seq])

      %{
        action: :retain,
        scope: scope,
        generation: generation,
        seq: seq,
        selection: selection,
        artifact: artifact,
        document: document,
        operation: operation,
        previous: state,
        content: bytes,
        digest: Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)
      }
    else
      query(p.db, "memory_retiring", [scope, generation])
      :idle
    end
  end

  def settle(p, _grants, %{action: :retire} = job, outcome) do
    transaction(p.db, fn ->
      Evidence.fence!(p, job.scope)

      if outcome == :deleted do
        write(p.db, "memory_retired", [job.scope, job.generation])
        :retired
      else
        :retry
      end
    end)
  end

  def settle(p, grants, %{action: :retain} = job, outcome) do
    p = Retention.sample(p, job.scope)
    reserve = if outcome == :verified, do: Budget.verify_reserve(p)

    transaction(p.db, fn ->
      Evidence.fence!(p, job.scope)
      identity = [job.scope, job.generation, job.seq, job.artifact, job.operation, job.document]

      case query(p.db, "memory_feed_state", identity) do
        [[state, _, _]] when state in ["retiring", "retired"] -> :withdrawn
        [[_, _, _]] when outcome == :conflict -> withdraw(p, job)
        [["ready", "applied", "current"]] -> :published
        [["building", "applied", "current"]] -> :applied
        [["building", "issued", "current"]] -> settle_issued(p, job, grants, outcome, reserve)
        [["building", "issued", _]] -> withdraw(p, job)
        _ -> fail(:stale_authority)
      end
    end)
  end

  # An explicit owner query is the only caller of recall. No source bytes
  # are sent to Hindsight during recall; its returned text is never released.
  def recall(p, scope, grants, config, question, permit) do
    p = Retention.sample(p, scope)

    prepared =
      snapshot(p.db, fn ->
        Evidence.fence!(p, scope)
        [[cut]] = query(p.db, "scope_cut", [scope])

        generations =
          ready_generations(p, scope, config, cut, grants)

        {cut, generations}
      end)

    case prepared do
      {:ok, {cut, generations}} ->
        deadline = System.monotonic_time(:millisecond) + 8_000
        allowed = fn -> System.monotonic_time(:millisecond) < deadline and permit.() end

        {attributed, queried, status} =
          Enum.reduce(generations, {[], 0, :available}, fn g, {acc, queried, state} ->
            recall_generation(allowed, config, g, question, acc, queried, state)
          end)

        Query.answer(p, scope, grants, question, %{
          cut: cut,
          semantic: attributed,
          memory: if(generations == [], do: :no_eligible_generation, else: status),
          memory_coverage: %{
            eligible: length(generations),
            queried: queried,
            matched: length(Enum.uniq_by(attributed, &elem(&1, 0))),
            omitted: length(generations) - queried
          }
        })

      _ ->
        Query.answer(p, scope, grants, question, %{memory: :unavailable})
    end
  end

  defp durable_originals?(originals, p, scope) do
    Enum.all?(originals, fn [_, id | _] ->
      case query(p.db, "retention_deadline", [scope, id]) do
        [[nil, _]] -> true
        [[_, 1]] -> true
        _ -> false
      end
    end)
  end

  defp prepare_generation(candidates, p, scope, fingerprint, grants) do
    case candidates do
      [] ->
        :idle

      rows ->
        generation = "g-" <> Evidence.id()
        cut = rows |> Enum.map(&List.last/1) |> Enum.max()

        write(p.db, "memory_generation", [
          scope,
          generation,
          fingerprint,
          generation,
          cut,
          scope,
          scope
        ])

        for {[selection, artifact, _], seq} <- Enum.with_index(rows, 1) do
          write(p.db, "memory_feed", [
            scope,
            generation,
            seq,
            selection,
            artifact,
            "d-" <> Evidence.id(),
            Ecto.UUID.generate()
          ])
        end

        [[^generation | _] = pending] =
          query(p.db, "memory_pending", [scope, fingerprint])

        job(p, scope, grants, pending)
    end
  end

  defp settle_issued(p, job, grants, :verified, reserve) do
    if Evidence.authorized?(p, job.scope, job.artifact, grants, "project") do
      if reserve != :ok, do: fail(:capacity)
      Budget.check!(p)
      result = apply_feed(p, job)
      Budget.check!(p)
      result
    else
      withdraw(p, job)
    end
  end

  defp settle_issued(p, job, _, _, _) do
    write(p.db, "memory_unknown", [job.scope, job.generation, job.seq, job.operation])
    :retry
  end

  defp apply_feed(p, job) do
    write(p.db, "memory_applied", [job.scope, job.generation, job.seq, job.operation])

    case query(p.db, "memory_outstanding", [job.scope, job.generation]) do
      [[0]] ->
        write(p.db, "memory_ready", [job.scope, job.generation])
        :published

      _ ->
        :applied
    end
  end

  defp withdraw(p, job) do
    write(p.db, "memory_retiring", [job.scope, job.generation])
    :withdrawn
  end

  defp recall_generation(allowed, config, g, question, acc, queried, state) do
    job = %{action: :recall, generation: g, question: question}

    with true <- allowed.(),
         {:ok, groups, coverage} when is_list(groups) and coverage in [:available, :partial] <-
           config.adapter.execute(Map.put(config, :permit, allowed), job) do
      groups = Enum.uniq(groups)
      status = if coverage == :partial or length(groups) > 4, do: :partial, else: state
      {acc ++ Enum.map(Enum.take(groups, 4), &{g, &1}), queried + 1, status}
    else
      false -> {acc, queried, :partial}
      _ -> {acc, queried + 1, :partial}
    end
  end

  defp withdraw_selection(old, p, scope, selection) do
    if old != [] do
      query(p.db, "memory_withdraw_selection", [scope, selection])
      query(p.db, "memory_supersede", [scope, selection])
    end
  end

  defp ready_generations(p, scope, config, cut, grants) do
    for [g] <- query(p.db, "memory_ready_generations", [scope, config.fingerprint, cut]),
        members = query(p.db, "memory_generation_members", [scope, g]),
        members != [] and length(members) <= 8,
        Enum.all?(members, fn [id] ->
          Evidence.authorized?(p, scope, id, grants, "answer") and
            Evidence.authorized?(p, scope, id, grants, "project")
        end),
        do: g
  end

  defp collect_candidates(count, p, scope, fingerprint, grants) do
    if count >= @max_segments do
      :capacity
    else
      candidates =
        query(p.db, "memory_unfed", [scope, fingerprint])
        |> Enum.filter(fn [_, artifact, _] ->
          Evidence.authorized?(p, scope, artifact, grants, "project")
        end)
        |> Enum.take(8)

      prepare_generation(candidates, p, scope, fingerprint, grants)
    end
  end

  defp pending_job(p, scope, grants, fingerprint) do
    case query(p.db, "memory_pending", [scope, fingerprint]) do
      [pending] ->
        job(p, scope, grants, pending)

      [] ->
        [[count]] = query(p.db, "memory_segment_count", [scope])

        collect_candidates(count, p, scope, fingerprint, grants)
    end
  end
end
