defmodule Jarvis.Journal.Memory do
  @moduledoc "Bounded immutable memory segments. Remote content is never the authority."
  import Jarvis.Journal.SQL
  alias Jarvis.Journal.{Evidence, Query}
  @max_segments 32

  # Select an exact supported claim, not the complete transient task body.
  # A finite input remains finite. Projection cannot extend its lifetime.
  def select(p, scope, grants, task, revision, claim, recorded) do
    result =
      transaction(p.db, fn ->
        Evidence.fence!(p, scope)
        [[_, ^revision]] = query(p.db, "task_selected_revision", [scope, task])
        [[field, ^claim]] = query(p.db, "task_claim_selected", [scope, task, claim])

        unless field in ~w(objective blocker activity significance disposition),
          do: fail(:ineligible_knowledge)

        unless Evidence.authorized?(p, scope, revision, grants, "owner_display") and
                 Evidence.authorized?(p, scope, claim, grants, "project"),
               do: fail(:denied)

        selection = task <> ":" <> field

        case query(p.db, "memory_selection", [scope, selection]) do
          [[_, _, ^claim]] ->
            :replayed

          old ->
            if old != [] do
              query(p.db, "memory_withdraw_selection", [scope, selection])
              query(p.db, "memory_supersede", [scope, selection])
            end

            %{bytes: bytes} = Evidence.verified_part(p.db, scope, claim, "body")
            [[next]] = query(p.db, "memory_next_revision", [scope, selection])
            originals = query(p.db, "lineage_originals", [scope, claim, scope, scope])

            durable =
              Enum.all?(originals, fn [_, id | _] ->
                query(p.db, "retention_deadline", [scope, id]) in [[[nil, 0]], [[nil, 1]]] or
                  match?([[_, 1]], query(p.db, "retention_deadline", [scope, id]))
              end)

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
                  "knowledge" => JSON.decode!(bytes)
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

  # Allocate a bounded immutable segment of eligible documents. The actual feed UUID
  # and document ID are persisted before the worker can perform a side effect.
  def prepare(p, scope, grants, config) do
    transaction(p.db, fn ->
      Evidence.fence!(p, scope)
      fingerprint = config.fingerprint

      case query(p.db, "memory_retire", [scope, fingerprint]) do
        [[generation]] ->
          %{action: :retire, scope: scope, generation: generation}

        [] ->
          case query(p.db, "memory_pending", [scope, fingerprint]) do
            [[generation, seq, selection, artifact, document, operation, state]] ->
              job(
                p,
                scope,
                grants,
                generation,
                seq,
                selection,
                artifact,
                document,
                operation,
                state
              )

            [] ->
              [[count]] = query(p.db, "memory_segment_count", [scope])

              if count >= @max_segments do
                :capacity
              else
                candidates =
                  query(p.db, "memory_unfed", [scope, fingerprint])
                  |> Enum.filter(fn [_, artifact, _] ->
                    Evidence.authorized?(p, scope, artifact, grants, "project")
                  end)
                  |> Enum.take(8)

                case candidates do
                  [] ->
                    :idle

                  rows ->
                    generation = "g-" <> id()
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
                        "d-" <> id(),
                        uuid()
                      ])
                    end

                    [[^generation, seq, selection, artifact, document, operation, state]] =
                      query(p.db, "memory_pending", [scope, fingerprint])

                    job(
                      p,
                      scope,
                      grants,
                      generation,
                      seq,
                      selection,
                      artifact,
                      document,
                      operation,
                      state
                    )
                end
              end
          end
      end
    end)
  end

  defp job(p, scope, grants, generation, seq, selection, artifact, document, operation, state) do
    if Evidence.authorized?(p, scope, artifact, grants, "project") do
      %{bytes: bytes} = Evidence.verified_part(p.db, scope, artifact, "body")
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

  def settle(p, grants, job, outcome) do
    transaction(p.db, fn ->
      Evidence.fence!(p, job.scope)

      case {job.action, outcome} do
        {:retire, :deleted} ->
          write(p.db, "memory_retired", [job.scope, job.generation])
          :retired

        {:retire, _} ->
          :retry

        {:retain, :verified} ->
          if Evidence.authorized?(p, job.scope, job.artifact, grants, "project") and
               query(p.db, "memory_current_feed", [
                 job.scope,
                 job.generation,
                 job.seq,
                 job.artifact,
                 job.operation
               ]) == [[1]] do
            write(p.db, "memory_applied", [job.scope, job.generation, job.seq, job.operation])

            case query(p.db, "memory_outstanding", [job.scope, job.generation]) do
              [[0]] ->
                write(p.db, "memory_ready", [job.scope, job.generation])
                :published

              _ ->
                :applied
            end
          else
            query(p.db, "memory_retiring", [job.scope, job.generation])
            :withdrawn
          end

        {:retain, :conflict} ->
          query(p.db, "memory_retiring", [job.scope, job.generation])
          :withdrawn

        {:retain, _} ->
          query(p.db, "memory_unknown", [job.scope, job.generation, job.seq, job.operation])
          :retry
      end
    end)
  end

  # An explicit owner query is the only caller of recall. No source bytes
  # are sent to Hindsight during recall; its returned text is never released.
  def recall(p, scope, grants, config, question, permit) do
    prepared =
      snapshot(p.db, fn ->
        Evidence.fence!(p, scope)
        [[cut]] = query(p.db, "scope_cut", [scope])

        generations =
          for [g] <- query(p.db, "memory_ready_generations", [scope, config.fingerprint, cut]),
              members = query(p.db, "memory_generation_members", [scope, g]),
              members != [] and length(members) <= 8,
              Enum.all?(members, fn [id] ->
                Evidence.authorized?(p, scope, id, grants, "answer") and
                  Evidence.authorized?(p, scope, id, grants, "project")
              end),
              do: g

        {cut, generations}
      end)

    case prepared do
      {:ok, {cut, generations}} ->
        deadline = System.monotonic_time(:millisecond) + 8_000
        allowed = fn -> System.monotonic_time(:millisecond) < deadline and permit.() end

        {attributed, queried, status} =
          Enum.reduce(generations, {[], 0, :available}, fn g, {acc, queried, state} ->
            if allowed.() do
              case config.adapter.execute(Map.put(config, :permit, allowed), %{
                     action: :recall,
                     generation: g,
                     question: question
                   }) do
                {:ok, groups} when is_list(groups) ->
                  {acc ++ Enum.map(Enum.take(groups, 4), &{g, &1}), queried + 1, state}

                _ ->
                  {acc, queried + 1, :partial}
              end
            else
              {acc, queried, :partial}
            end
          end)

        Query.answer(p, scope, grants, question, %{
          cut: cut,
          semantic: attributed,
          memory: if(generations == [], do: :no_eligible_generation, else: status),
          memory_coverage: %{
            eligible: length(generations),
            queried: queried,
            omitted: length(generations) - queried
          }
        })

      _ ->
        Query.answer(p, scope, grants, question, %{memory: :unavailable})
    end
  end

  # An opaque remote candidate is usable only when every supplied document
  # resolves to an eligible local selection. No remote summary is returned.
  def candidates(p, scope, grants, generation, cut, documents)
      when is_list(documents) and length(documents) in 1..16 do
    snapshot(p.db, fn ->
      Evidence.fence!(p, scope)

      rows =
        Enum.map(Enum.uniq(documents), fn doc ->
          case query(p.db, "memory_candidate", [scope, generation, doc, cut]) do
            [[id]] ->
              if Evidence.authorized?(p, scope, id, grants, "answer"), do: id, else: fail(:denied)

            _ ->
              fail(:unattributed)
          end
        end)

      rows
    end)
  end

  defp id, do: Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)

  defp uuid do
    <<a::32, b::16, c::16, d::16, e::48>> = :crypto.strong_rand_bytes(16)

    Enum.zip(
      [
        a,
        b,
        Bitwise.bor(Bitwise.band(c, 0xFFF), 0x4000),
        Bitwise.bor(Bitwise.band(d, 0x3FFF), 0x8000),
        e
      ],
      [8, 4, 4, 4, 12]
    )
    |> Enum.map_join("-", fn {n, size} ->
      n |> Integer.to_string(16) |> String.downcase() |> String.pad_leading(size, "0")
    end)
  end
end
