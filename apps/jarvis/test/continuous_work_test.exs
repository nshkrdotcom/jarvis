defmodule Jarvis.ContinuousWorkTest do
  use ExUnit.Case, async: true
  alias Jarvis.Contracts.EvidenceIdentity
  alias Jarvis.Contracts.EvidenceIdentity.Gap
  alias Jarvis.Core.{ContinuousWork, SourceItem}
  alias Jarvis.Journal
  alias Jarvis.Journal.{Database, Context, Interpretation, Query, Enrichment, Continuity}

  @window String.duplicate("a", 32)
  @control String.duplicate("b", 32)
  @scope "desktop"
  @png Base.decode64!(
         "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a9RcAAAAASUVORK5CYII="
       )

  defp parameters(rep, adapter, locator) do
    %{
      profile: "p",
      store: "s",
      guard: "g",
      revision: 1,
      digest: :crypto.strong_rand_bytes(32),
      secret: :crypto.strong_rand_bytes(32),
      limits: Jarvis.Contracts.ProfileLimits.defaults(),
      available_bytes: fn -> {:ok, 4_294_967_296} end,
      db: nil,
      stream: {@scope, adapter, "main"},
      locator: locator,
      adapter: adapter,
      representation: rep,
      scope_epoch: 1,
      policy_rev: 1,
      expiry_clock: fn _ -> flunk("ordinary work must not sample an expiry clock") end,
      rules:
        JSON.encode!(
          for purpose <- ~w(capture retain owner_display index answer extract interpret project),
              do: %{"purpose" => purpose, "locator" => locator, "representation" => rep}
        )
    }
  end

  defp open(dir, p) do
    path = Path.join(dir, "journal.db")
    assert :ok = Database.create(path, p)
    on_exit(fn -> assert :ok = Database.seal(path) end)
    db = start_supervised!(%{id: Database, type: :supervisor, start: {Database, :open, [path]}})
    assert {:ok, p} = Journal.boot(%{p | db: db})
    assert {:ok, _} = Journal.arm(p)
    assert {:ok, %{generation: writer}} = Journal.handoff(p)
    {p, writer, path}
  end

  defp admit(p, writer, first, previous, next, items, recorded \\ 10) do
    Journal.admit(
      p,
      writer,
      first,
      previous,
      next,
      items,
      recorded,
      System.monotonic_time(:millisecond) + 5000
    )
  end

  defp grants(p) do
    %{
      p.stream => %{
        retain: true,
        extract: true,
        owner_display: true,
        answer: true,
        project: true,
        interpret: %{route: Jarvis.TestInference.route(%{})}
      }
    }
  end

  defp item(kind, rep, resource, pos, fields, parts \\ []) do
    %EvidenceIdentity{
      kind: kind,
      schema: 1,
      upstream_key: "occ-#{pos}",
      upstream_rev: "1",
      resource: resource,
      representation: rep,
      origins: [["source", pos, pos, nil, pos, pos + 1]],
      occurred_us: pos,
      time_basis: "source_utc",
      uncertainty_us: nil,
      fields: fields,
      parts: parts
    }
  end

  defp text(pos, value) do
    item(
      "desktop.text",
      "desktop.content",
      "desktop:" <> @window,
      pos,
      %{
        "window" => @window,
        "control" => @control,
        "mechanism" => "uia_text",
        "coverage" => "complete",
        "protected" => false
      },
      [%{key: "text", media: "text/plain", fidelity: "source_text", bytes: value, extent: nil}]
    )
  end

  defp button(pos, role) do
    item("desktop.accessibility", "desktop.measured", "desktop:" <> @window, pos, %{
      "window" => @window,
      "control" => @control,
      "target" => @control,
      "role" => role,
      "protected" => false
    })
  end

  defp frame(pos) do
    item(
      "desktop.frame",
      "desktop.visual",
      "desktop:" <> @window,
      pos,
      %{
        "window" => @window,
        "mechanism" => "wgc",
        "width" => 1,
        "height" => 1,
        "protected" => false,
        "coverage" => "complete"
      },
      [%{key: "frame", media: "image/png", fidelity: "bytes", bytes: @png, extent: nil}]
    )
  end

  @tag :tmp_dir
  test "UIA originals are permanent, searchable, and exactly replayed after restart", %{
    tmp_dir: dir
  } do
    {p, gen, path} = open(dir, parameters("desktop.content", "desktop", "desktop"))
    evidence = text(1, "The destination is read-only")

    assert {:ok, %{dispositions: [%{artifact: original}]}} =
             admit(p, gen, 1, nil, "one", [evidence])

    assert {:ok, %{dispositions: [%{artifact: ^original}]}} =
             admit(p, gen, 1, nil, "one", [evidence])

    assert {:ok, [%{id: ^original, text: "The destination is read-only"}]} = Journal.history(p)
    stop_supervised!(Database)
    assert :ok = Database.seal(path)
    db = start_supervised!(%{id: Database, type: :supervisor, start: {Database, :open, [path]}})
    assert {:ok, p} = Journal.boot(%{p | db: db})
    assert {:ok, _} = Journal.arm(p)
    assert {:ok, _} = Context.discover(p, @scope, grants(p), 10 * 365 * 86_400_000_000)
    assert {:ok, [%{id: ^original}]} = Journal.history(p)

    assert {:ok, %{entries: [%{id: ^original} | _]}} =
             Query.answer(p, @scope, grants(p), "read-only")
  end

  @tag :tmp_dir
  test "protected or misattributed UIA evidence cannot advance the committed cursor", %{
    tmp_dir: dir
  } do
    {p, gen, _} = open(dir, parameters("desktop.content", "desktop", "desktop"))
    valid = text(1, "Export")
    protected = put_in(valid.fields["protected"], true)
    assert {:error, :invalid_item} = admit(p, gen, 1, nil, "bad", [protected])
    wrong_window = %{valid | resource: "desktop:" <> @control}
    assert {:error, :invalid_item} = admit(p, gen, 1, nil, "bad", [wrong_window])
    assert {:ok, %{next_seq: 2}} = admit(p, gen, 1, nil, "good", [valid])
  end

  @tag :tmp_dir
  test "pressure rejects a new page, never erases the last committed original", %{tmp_dir: dir} do
    {p, gen, _} = open(dir, parameters("desktop.content", "desktop", "desktop"))

    assert {:ok, %{dispositions: [%{artifact: id}]}} =
             admit(p, gen, 1, nil, "one", [text(1, "Export")])

    full = %{p | available_bytes: fn -> {:ok, 0} end}
    assert {:error, :capacity} = admit(full, gen, 2, "one", "two", [text(2, "Retry")])
    assert {:ok, [%{id: ^id}]} = Journal.history(p)
    assert {:ok, %{next_seq: 3}} = admit(p, gen, 2, "one", "two", [text(2, "Retry")])
  end

  @tag :tmp_dir
  @tag :sprint
  test "rule-only retry and queue acknowledgement settle with no issued provider receipt", %{
    tmp_dir: dir
  } do
    {p, gen, path} = open(dir, parameters("desktop.measured", "desktop", "desktop"))

    events =
      Enum.with_index(~w(invoke blocker invoke queue_ack), 1)
      |> Enum.map(fn {r, n} -> button(n, r) end)

    assert {:ok, %{dispositions: dispositions}} = admit(p, gen, 1, nil, "four", events)
    ids = Enum.map(dispositions, & &1.artifact)
    assert {:ok, _} = Context.discover(p, @scope, grants(p), 3_000_000)
    assert {:ok, [unit | _]} = Interpretation.pending_units(p, @scope)

    assert {:ok, %{packet: packet} = job} =
             Interpretation.prepare(p, @scope, grants(p), 3_000_001, unit)

    assert {:rule, proposal} = ContinuousWork.plan(packet)
    # DO NOT call provider_phase/3. A deterministic attempt must use its own proof.
    assert {:ok, :accepted} =
             Interpretation.settle(p, grants(p), job, {:deterministic, proposal}, 3_000_002)

    assert {:ok, %{tasks: [%{id: task} | _]}} = Query.current(p, @scope, grants(p))
    stop_supervised!(Database)
    assert :ok = Database.seal(path)
    db = start_supervised!(%{id: Database, type: :supervisor, start: {Database, :open, [path]}})
    assert {:ok, p} = Journal.boot(%{p | db: db})
    assert {:ok, _} = Journal.arm(p)
    assert {:ok, view} = Journal.Tasks.resume(p, @scope, grants(p), task, 9999, 4_000_000)
    assert Enum.any?(view.claims, &(&1.value["value"] == "retry"))
    assert Enum.all?(view.originals, &(&1.id in ids))
    refute Enum.any?(view.claims, &(&1.value["value"] == "completed"))
  end

  @tag :tmp_dir
  @tag :sprint
  test "semantic demand consumes real text, and interruption yields restart-safe unfinished work",
       %{tmp_dir: dir} do
    {p, gen, _} = open(dir, parameters("desktop.content", "desktop", "desktop"))

    assert {:ok, %{dispositions: [%{artifact: original}]}} =
             admit(p, gen, 1, nil, "one", [text(1, "Export failed: destination read-only")])

    assert {:ok, _} = Context.discover(p, @scope, grants(p), 3_000_000)
    assert {:ok, [unit]} = Interpretation.pending_units(p, @scope)

    assert {:ok, %{packet: packet} = job} =
             Interpretation.prepare(p, @scope, grants(p), 3_000_001, unit)

    assert {:semantic, _} = ContinuousWork.plan(packet)
    [ref] = packet.primary_refs
    assert packet.refs[ref].id == original
    assert packet.refs[ref].bytes =~ "destination read-only"

    response = %{
      "changes" => [
        %{
          "operation" => "assert",
          "subject_ref" => "new1",
          "field" => "blocker",
          "value" => "destination read-only",
          "confidence" => "medium",
          "refs" => [ref]
        }
      ],
      "links" => [],
      "alternatives" => [],
      "questions" => []
    }

    assert {:ok, :ok} = Interpretation.provider_phase(p, job, :issued)
    assert {:ok, :ok} = Interpretation.provider_phase(p, job, :returned)
    assert {:ok, :accepted} = Interpretation.settle(p, grants(p), job, {:ok, response}, 3_000_002)

    assert {:ok, _} =
             admit(p, gen, 2, "one", "two", [
               %Gap{reason: "unavailable", count: nil, start_us: 2, end_us: 3}
             ])

    assert {:ok, %{completion: :unknown, originals: originals}} =
             Continuity.current(p, @scope, grants(p))

    assert original in originals
  end

  @tag :tmp_dir
  @tag :sprint
  @tag :deferred_acquisition
  test "pixel-only source survives exact admission and OCR cannot cite a different frame", %{
    tmp_dir: dir
  } do
    {p, gen, _} = open(dir, parameters("desktop.visual", "desktop", "desktop"))
    bad_frame = frame(1)

    assert {:error, :invalid_item} =
             admit(p, gen, 1, nil, "bad", [put_in(bad_frame.fields["width"], 2)])

    assert {:ok, %{dispositions: [%{artifact: original}]}} =
             admit(p, gen, 1, nil, "one", [frame(1)])

    assert {:ok, %{bytes: @png}} =
             Journal.SQL.snapshot(p.db, fn ->
               Journal.Evidence.verified_part(p.db, @scope, original, "frame")
             end)

    assert {:error, :denied} = Enrichment.prepare(p, @scope, %{}, original, :ocr)
    assert {:ok, job} = Enrichment.prepare(p, @scope, grants(p), original, :ocr)
    region = %{x: 0, y: 0, width: 1, height: 1}

    assert {:error, :unsupported} =
             Enrichment.settle(p, @scope, grants(p), job, %{
               original: "different",
               text: "Export",
               region: region
             })

    assert {:ok, result} =
             Enrichment.settle(p, @scope, grants(p), job, %{
               original: original,
               text: "Export",
               region: region
             })

    assert result != original

    assert {:ok, %{entries: [%{id: ^original} | _]}} =
             Query.answer(p, @scope, grants(p), "Export")
  end

  test "cross-environment association requires exact owner binding and resource revision" do
    windows = %{workspace: "win", resource: "editor-1", revision: "rev1"}
    guest = %{workspace: "guest", resource: "repo-1", revision: "rev1"}
    binding = [{"win", "editor-1", "guest", "repo-1"}]
    assert {:error, :unproven_identity} = ContinuousWork.link_workspace(windows, guest, [])

    assert {:error, :unproven_identity} =
             ContinuousWork.link_workspace(windows, %{guest | revision: "rev2"}, binding)

    assert {:ok, {"win", "editor-1", "guest", "repo-1", "rev1"}} =
             ContinuousWork.link_workspace(windows, guest, binding)
  end

  @tag :tmp_dir
  test "guest-native reported test result is bound to the enrolled workspace, not a shell string",
       %{tmp_dir: dir} do
    {p, gen, _} = open(dir, parameters("workspace.events", "workspace", "guest"))
    resource = SourceItem.resource_id("guest", "repo")

    row =
      item("workspace.event", "workspace.events", resource, 1, %{
        "workspace" => "guest",
        "resource" => "repo",
        "revision" => "rev1",
        "operation" => "run_result",
        "coverage" => "complete",
        "run" => "run1",
        "outcome" => "failed"
      })

    assert {:error, :invalid_item} =
             admit(p, gen, 1, nil, "bad", [put_in(row.fields["workspace"], "other")])

    assert {:error, :invalid_item} =
             admit(p, gen, 1, nil, "bad", [put_in(row.fields["command"], "not a source field")])

    assert {:ok, %{next_seq: 2}} = admit(p, gen, 1, nil, "one", [row])
  end

  @tag :tmp_dir
  @tag :sprint
  @tag :deferred_acquisition
  test "audio originals are explicit, transcription is derived and has exact time support", %{
    tmp_dir: dir
  } do
    {p, gen, _} = open(dir, parameters("audio.chunks", "audio", "audio"))

    row =
      item(
        "audio.chunk",
        "audio.chunks",
        "audio",
        1,
        %{
          "device" => "mic",
          "incarnation" => "device-epoch",
          "first_sample" => 0,
          "sample_count" => 160,
          "sample_rate" => 16_000,
          "channels" => 1,
          "sample_format" => "s16le",
          "protected" => false
        },
        [
          %{
            key: "audio",
            media: "audio/pcm",
            fidelity: "bytes",
            bytes: :binary.copy(<<0>>, 320),
            extent: nil
          }
        ]
      )

    assert {:ok, %{dispositions: [%{artifact: original}]}} = admit(p, gen, 1, nil, "one", [row])
    assert {:ok, job} = Enrichment.prepare(p, @scope, grants(p), original, :transcribe)

    assert {:error, :unsupported} =
             Enrichment.settle(p, @scope, grants(p), job, %{
               original: original,
               text: "words",
               first_sample: 0,
               end_sample: 161
             })

    assert {:ok, derived} =
             Enrichment.settle(p, @scope, grants(p), job, %{
               original: original,
               text: "words",
               first_sample: 0,
               end_sample: 160
             })

    assert derived != original
  end

  @tag :sprint
  test "shared Hindsight generation cannot overlap the interactive model lane" do
    capacity =
      start_supervised!(%{id: Jarvis.Capacity, start: {Jarvis.Capacity, :start_link, [self()]}})

    assert :ok = Jarvis.Capacity.acquire(capacity, :model, self(), :binding, :interpret)
    assert {:error, :busy} = Jarvis.Capacity.acquire_memory(capacity, self(), :binding)
    assert :ok = Jarvis.Capacity.release(capacity, :model, self(), :binding, :interpret)
    assert :ok = Jarvis.Capacity.acquire_memory(capacity, self(), :binding)

    assert {:error, :busy} =
             Jarvis.Capacity.acquire(capacity, :model, self(), :binding, :interpret)

    # Implementation must not release on HTTP 202; call release only after
    # independently verified async completion, including on recovery.
    assert :ok = Jarvis.Capacity.release_memory(capacity, self(), :binding)
    assert :ok = Jarvis.Capacity.acquire(capacity, :model, self(), :binding, :interpret)
  end

  test "production Hindsight identity does not accept embedded DB or floating tags" do
    alias Jarvis.Cognition.Hindsight

    manifest = %{
      image: String.duplicate("a", 64),
      openapi: String.duplicate("b", 64),
      postgres_major: 15,
      pgvector_version: "0.8.0",
      placement: :wsl,
      compute: :shared
    }

    assert {:ok, ^manifest} = Hindsight.production_identity(manifest)

    assert {:error, :unqualified_memory} =
             Hindsight.production_identity(%{manifest | image: "latest"})

    assert {:error, :unqualified_memory} =
             Hindsight.production_identity(%{manifest | postgres_major: 0})
  end
end
