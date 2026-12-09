defmodule Jarvis.CheckoutPageTest do
  use ExUnit.Case, async: true
  alias Jarvis.{Observation, Store.SQLite}
  alias Jarvis.Core.Ledger

  @commit String.duplicate("a", 40)
  @next_commit String.duplicate("b", 40)
  @facts %{
    "branch" => "main",
    "staged" => 0,
    "modified" => 0,
    "untracked" => 0,
    "conflicted" => 0
  }

  defp sample(offset, examined, remaining, commit \\ @commit, parent \\ nil) do
    text = "Historical source page #{offset}"
    digest = Base.encode16(:crypto.hash(:sha256, text), case: :lower)

    %{
      "application" => nil,
      "resource_id" => "history",
      "label" => "Committed checkout changes",
      "revision" => digest,
      "text" => text,
      "scan" => @facts,
      "representation" => "git_commit",
      "complete" => false,
      "content_sha256" => digest,
      "commit" => commit,
      "parent" => parent,
      "coverage" => %{
        "paths" => 9,
        "offset" => offset,
        "examined" => examined,
        "remaining" => remaining,
        "included" => examined,
        "withheld" => 0,
        "partial" => true
      }
    }
  end

  defp admit(server, gen, seq, sample, previous \\ nil) do
    Jarvis.ingest(server, %Observation{
      source_id: "checkout",
      generation: gen,
      sequence: seq,
      kind: :checkout_commit,
      data: %{project_id: "work", sample: sample, previous: previous}
    })
  end

  defp connect(server) do
    :ok = Jarvis.configure_checkout(server, ["work"])
    {:ok, gen} = Jarvis.connect_source(server, "checkout")
    gen
  end

  test "paged coverage distinguishes unexamined paths from withheld paths" do
    first = sample(0, 4, 5)
    assert Observation.work_sample?(first)
    refute Observation.work_sample?(put_in(first, ["coverage", "remaining"], 4))
    refute Observation.work_sample?(put_in(first, ["coverage", "withheld"], 1))
    refute Observation.work_sample?(put_in(first, ["coverage", "partial"], false))
    refute Observation.work_sample?(Map.put(first, "complete", true))
    assert Observation.work_sample?(sample(8, 1, 0))
    assert Ledger.valid?(Map.delete(Ledger.new(), "checkout_progress"))
  end

  test "commit position is atomic, rejects gaps, survives SQLite restart and forgetting" do
    dir =
      Path.join(System.tmp_dir!(), "jarvis-pages-" <> Base.encode16(:crypto.strong_rand_bytes(8)))

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    opts = [
      store: {SQLite, Path.join(dir, "profile.db")},
      sources: ["checkout"],
      checkout_source: "checkout",
      projects: ["work"]
    ]

    {:ok, server} = Jarvis.start_link(opts)

    try do
      gen = connect(server)
      assert :ok = admit(server, gen, 1, sample(0, 4, 5))
      assert {:ok, nil} = Jarvis.checkout_frontier(server, "work")

      assert {:ok,
              %{
                "frontier" => nil,
                "progress" => %{"commit" => @commit, "next" => 4},
                "coverage" => %{
                  "target" => @commit,
                  "retained_pages" => 1,
                  "contiguous_examined" => 4,
                  "path_coverage_complete" => false,
                  "semantic_pages" => 1,
                  "accepted_pages" => 0
                }
              }} =
               Jarvis.checkout_position(server, "work")

      assert {:error, :checkout_page_changed} = admit(server, gen, 2, sample(0, 4, 5))
      assert {:error, :checkout_page_changed} = admit(server, gen, 2, sample(8, 1, 0))

      assert {:error, :checkout_page_changed} =
               admit(server, gen, 2, sample(4, 4, 1, @next_commit))

      assert {:ok, %{"work_samples" => [_]}} = Jarvis.world_model(server, "work")
    after
      GenServer.stop(server)
    end

    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert {:ok,
              %{
                "frontier" => nil,
                "progress" => %{"commit" => @commit, "next" => 4},
                "coverage" => %{
                  "target" => @commit,
                  "retained_pages" => 1,
                  "contiguous_examined" => 4,
                  "path_coverage_complete" => false,
                  "semantic_pages" => 1,
                  "accepted_pages" => 0
                }
              }} =
               Jarvis.checkout_position(server, "work")

      gen = connect(server)
      assert :ok = admit(server, gen, 1, sample(4, 4, 1))
      assert {:ok, nil} = Jarvis.checkout_frontier(server, "work")
      assert :ok = admit(server, gen, 2, sample(8, 1, 0))

      assert {:ok,
              %{
                "frontier" => @commit,
                "progress" => nil,
                "coverage" => %{
                  "target" => @commit,
                  "retained_pages" => 3,
                  "paths" => 9,
                  "contiguous_examined" => 9,
                  "path_coverage_complete" => true,
                  "semantic_pages" => 3,
                  "accepted_pages" => 0,
                  "complete_text" => false
                }
              }} = Jarvis.checkout_position(server, "work")

      assert {:ok, %{"work_samples" => ids, "evidence" => evidence}} =
               Jarvis.world_model(server, "work")

      by_id = Map.new(evidence, &{&1["id"], &1})
      rows = Enum.map(ids, &Map.fetch!(by_id, &1))
      assert Enum.sort(Enum.map(rows, &get_in(&1, ["data", "coverage", "offset"]))) == [0, 4, 8]
      assert :ok = admit(server, gen, 3, sample(0, 4, 5, @next_commit, @commit), @commit)
      assert :ok = Jarvis.configure_checkout(server, [])
      assert {:error, _} = admit(server, gen, 4, sample(4, 4, 1, @next_commit, @commit), @commit)
      assert :ok = Jarvis.pause(server)
      assert :ok = Jarvis.clear_history(server, "work")

      assert {:ok,
              %{
                "frontier" => @next_commit,
                "progress" => nil,
                "coverage" => %{
                  "target" => @next_commit,
                  "retained_pages" => 0,
                  "paths" => nil,
                  "contiguous_examined" => nil,
                  "path_coverage_complete" => false
                }
              }} =
               Jarvis.checkout_position(server, "work")

      assert {:ok, %{"work_samples" => []}} = Jarvis.world_model(server, "work")
    after
      GenServer.stop(server)
    end
  end

  test "legacy sampling and missing prefix never imply complete retained coverage" do
    alias Jarvis.Core.WorldModel.Knowledge
    base = put_in(Ledger.new(), ["checkout_frontiers", "work"], @commit)
    legacy = sample(0, 4, 5)

    legacy =
      put_in(legacy["coverage"], %{
        "paths" => 9,
        "included" => 4,
        "withheld" => 5,
        "partial" => true
      })

    ledger = Knowledge.record_work(base, "work", legacy, "checkout", 1_700_000_000_000)

    assert %{
             "legacy_sampling" => true,
             "contiguous_examined" => nil,
             "path_coverage_complete" => false
           } =
             Knowledge.checkout_coverage(ledger, "work", "checkout")

    ledger = Knowledge.record_work(ledger, "work", sample(8, 1, 0), "checkout", 1_700_000_000_001)

    assert %{
             "legacy_sampling" => false,
             "contiguous_examined" => 0,
             "retained_pages" => 1,
             "path_coverage_complete" => false
           } = Knowledge.checkout_coverage(ledger, "work", "checkout")
  end

  test "reconciliation is fenced, retains old work and requires a completed retained base" do
    replacement = String.duplicate("c", 40)
    unknown = String.duplicate("d", 40)

    server =
      start_supervised!(
        {Jarvis,
         [sources: ["desktop", "checkout"], checkout_source: "checkout", projects: ["work"]]}
      )

    gen = connect(server)

    reconcile = fn source, generation, seq, previous, base, head ->
      Jarvis.ingest(server, %Observation{
        source_id: source,
        generation: generation,
        sequence: seq,
        kind: :checkout_reconcile,
        data: %{project_id: "work", previous: previous, base: base, head: head}
      })
    end

    assert :ok = admit(server, gen, 1, sample(0, 4, 5))
    assert :ok = admit(server, gen, 2, sample(4, 4, 1))
    assert :ok = admit(server, gen, 3, sample(8, 1, 0))
    assert :ok = admit(server, gen, 4, sample(0, 4, 5, @next_commit, @commit), @commit)

    assert {:error, :checkout_page_in_progress} =
             reconcile.("checkout", gen, 5, @commit, @next_commit, replacement)

    assert :ok = admit(server, gen, 5, sample(4, 4, 1, @next_commit, @commit), @commit)
    assert :ok = admit(server, gen, 6, sample(8, 1, 0, @next_commit, @commit), @commit)
    assert {:ok, %{"work_samples" => before}} = Jarvis.world_model(server, "work")

    assert {:error, :checkout_recovery_base_unretained} =
             reconcile.("checkout", gen, 7, @next_commit, unknown, replacement)

    assert {:error, :checkout_frontier_changed} =
             reconcile.("checkout", gen, 7, unknown, @commit, replacement)

    {:ok, desktop} = Jarvis.connect_source(server, "desktop")
    assert {:error, _} = reconcile.("desktop", desktop, 1, @next_commit, @commit, replacement)
    assert :ok = reconcile.("checkout", gen, 7, @next_commit, @commit, replacement)

    assert {:ok,
            %{
              "frontier" => @commit,
              "progress" => nil,
              "reconciliation" => %{
                "previous" => @next_commit,
                "base" => @commit,
                "head" => ^replacement,
                "count" => 1
              }
            }} =
             Jarvis.checkout_position(server, "work")

    assert {:ok, %{"work_samples" => ^before}} = Jarvis.world_model(server, "work")
    assert :ok = admit(server, gen, 8, sample(0, 4, 5, replacement, @commit), @commit)
    assert :ok = admit(server, gen, 9, sample(4, 4, 1, replacement, @commit), @commit)
    assert :ok = admit(server, gen, 10, sample(8, 1, 0, replacement, @commit), @commit)
    assert {:ok, ^replacement} = Jarvis.checkout_frontier(server, "work")
    assert :ok = Jarvis.configure_checkout(server, [])
    assert {:error, _} = reconcile.("checkout", gen, 11, replacement, @commit, unknown)
    assert Ledger.valid?(Map.delete(Ledger.new(), "checkout_reconciliations"))
  end

  defp repair(server, gen, seq, page, frontier, source \\ "checkout") do
    Jarvis.ingest(server, %Observation{
      source_id: source,
      generation: gen,
      sequence: seq,
      kind: :checkout_backfill,
      data: %{project_id: "work", sample: page, previous: frontier}
    })
  end

  test "retained historical gaps are repaired atomically without moving the live frontier" do
    dir =
      Path.join(
        System.tmp_dir!(),
        "jarvis-backfill-" <> Base.encode16(:crypto.strong_rand_bytes(8))
      )

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    opts = [
      store: {SQLite, Path.join(dir, "profile.db")},
      sources: ["checkout", "desktop"],
      checkout_source: "checkout",
      projects: ["work"]
    ]

    legacy =
      put_in(sample(0, 4, 5), ["coverage"], %{
        "paths" => 9,
        "included" => 4,
        "withheld" => 5,
        "partial" => true
      })

    {:ok, server} = Jarvis.start_link(opts)

    try do
      gen = connect(server)
      assert :ok = admit(server, gen, 1, legacy)
      assert :ok = admit(server, gen, 2, sample(0, 9, 0, @next_commit, @commit), @commit)

      assert {:ok,
              %{
                "frontier" => @next_commit,
                "backfill" => %{
                  "status" => "pending",
                  "incomplete_commits" => 1,
                  "candidate" => %{"commit" => @commit, "next" => 0}
                }
              }} = Jarvis.checkout_position(server, "work")

      assert {:error, :checkout_frontier_changed} =
               repair(server, gen, 3, sample(0, 4, 5), @commit)

      assert {:error, :checkout_backfill_changed} =
               repair(server, gen, 3, sample(4, 4, 1), @next_commit)

      {:ok, desktop} = Jarvis.connect_source(server, "desktop")
      assert {:error, _} = repair(server, desktop, 1, sample(0, 4, 5), @next_commit, "desktop")
      assert :ok = repair(server, gen, 3, sample(0, 4, 5), @next_commit)

      assert {:ok, %{"frontier" => @next_commit, "backfill" => %{"candidate" => %{"next" => 4}}}} =
               Jarvis.checkout_position(server, "work")
    after
      GenServer.stop(server)
    end

    {:ok, server} = Jarvis.start_link(opts)

    try do
      gen = connect(server)

      assert {:ok,
              %{
                "frontier" => @next_commit,
                "backfill" => %{"candidate" => %{"commit" => @commit, "next" => 4}}
              }} = Jarvis.checkout_position(server, "work")

      assert :ok = repair(server, gen, 1, sample(4, 4, 1), @next_commit)
      assert :ok = repair(server, gen, 2, sample(8, 1, 0), @next_commit)

      assert {:ok,
              %{
                "frontier" => @next_commit,
                "backfill" => %{
                  "status" => "no_retained_gaps",
                  "incomplete_commits" => 0,
                  "candidate" => nil
                }
              }} = Jarvis.checkout_position(server, "work")

      assert {:ok, %{"work_samples" => ids, "evidence" => evidence}} =
               Jarvis.world_model(server, "work")

      by_id = Map.new(evidence, &{&1["id"], &1})
      rows = Enum.map(ids, &Map.fetch!(by_id, &1))
      older = Enum.filter(rows, &(&1["data"]["commit"] == @commit))
      assert length(older) == 4

      assert Enum.sort(Enum.map(older, &get_in(&1, ["data", "coverage", "offset"]))) == [
               0,
               4,
               8,
               nil
             ]

      assert Enum.any?(rows, &(&1["data"]["commit"] == @next_commit))

      assert {:error, :checkout_backfill_changed} =
               repair(server, gen, 3, sample(8, 1, 0), @next_commit)

      assert :ok = Jarvis.configure_checkout(server, [])
      assert {:error, _} = repair(server, gen, 3, sample(0, 4, 5), @next_commit)
      assert :ok = Jarvis.pause(server)
      assert :ok = Jarvis.clear_history(server, "work")

      assert {:ok,
              %{
                "frontier" => @next_commit,
                "backfill" => %{"status" => "no_retained_gaps", "candidate" => nil}
              }} = Jarvis.checkout_position(server, "work")
    after
      GenServer.stop(server)
    end
  end

  test "optional SQLite backfill reserves metadata snapshot headroom" do
    assert SQLite.backfill_fits?(%{"sample" => "small"})
    refute SQLite.backfill_fits?(%{"sample" => String.duplicate("x", 15_000_000)})
  end

  test "backfill has explicit capacity backpressure and does not evict any row" do
    alias Jarvis.Core.WorldModel.Knowledge
    base = put_in(Ledger.new(), ["checkout_frontiers", "work"], @commit)

    legacy =
      put_in(sample(0, 4, 5), ["coverage"], %{
        "paths" => 9,
        "included" => 4,
        "withheld" => 5,
        "partial" => true
      })

    ledger = Knowledge.record_work(base, "work", legacy, "checkout", 1_700_000_000_000)
    capacity = Knowledge.checkout_backfill(ledger, "work", "checkout")["capacity"]

    ledger =
      Enum.reduce(1..(capacity - 1), ledger, fn index, acc ->
        row = sample(0, 9, 0, String.pad_leading(Integer.to_string(index, 16), 40, "0"))
        Knowledge.record_work(acc, "work", row, "checkout", 1_700_000_000_000 + index)
      end)

    assert %{"status" => "retention_full", "candidate" => nil, "work_samples" => ^capacity} =
             Knowledge.checkout_backfill(ledger, "work", "checkout")

    assert {:error, :checkout_history_full} =
             Knowledge.record_backfill(
               ledger,
               "work",
               sample(0, 4, 5),
               "checkout",
               @commit,
               1_700_000_001_000
             )
  end

  test "full checkout ledger preserves even nonsemantic evidence and accepts duplicates" do
    alias Jarvis.Core.WorldModel.Knowledge
    now = 1_700_000_000_000
    base = Ledger.new()

    oldest =
      put_in(sample(0, 9, 0), ["coverage"], %{
        "paths" => 9,
        "offset" => 0,
        "examined" => 9,
        "remaining" => 0,
        "included" => 0,
        "withheld" => 9,
        "partial" => true
      })

    ledger = Knowledge.record_work(base, "work", oldest, "checkout", now)
    refute Knowledge.semantic_work?(hd(ledger["work_samples"]))
    capacity = Knowledge.checkout_backfill(ledger, "work", "checkout")["capacity"]

    ledger =
      Enum.reduce(1..(capacity - 1), ledger, fn index, acc ->
        row = sample(0, 9, 0, String.pad_leading(Integer.to_string(index, 16), 40, "0"))
        {:ok, next} = Knowledge.record_checkout_work(acc, "work", row, "checkout", now + index)
        next
      end)

    assert length(ledger["work_samples"]) == capacity
    assert List.last(ledger["work_samples"])["data"]["commit"] == @commit
    latest = Map.delete(hd(ledger["work_samples"])["data"], "source_id")

    assert {:ok, ^ledger} =
             Knowledge.record_checkout_work(ledger, "work", latest, "checkout", now + capacity)

    incoming = sample(0, 9, 0, @next_commit)

    assert {:error, :checkout_history_full} =
             Knowledge.record_checkout_work(ledger, "work", incoming, "checkout", now + capacity)

    assert {:error, :checkout_history_full} =
             Knowledge.record_legacy_work(
               ledger,
               "work",
               incoming,
               "desktop",
               "checkout",
               now + capacity
             )
  end
end
