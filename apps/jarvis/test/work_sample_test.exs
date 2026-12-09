defmodule Jarvis.WorkSampleTest do
  use ExUnit.Case, async: true

  alias Jarvis.{Observation, Cognition.Route, Host.Stream}
  alias Jarvis.Core.Ledger
  alias Jarvis.Core.WorldModel.{Knowledge, Interpretation}
  alias Jarvis.Store.SQLite

  @now 1_700_000_000_000
  @facts %{
    "branch" => "main",
    "modified" => 1,
    "staged" => 0,
    "untracked" => 0,
    "conflicted" => 0
  }

  defp sample(text) do
    %{
      "application" => "code",
      "resource_id" => "resource",
      "label" => "lib/work.ex",
      "revision" => Base.encode16(:crypto.hash(:sha256, text), case: :lower),
      "text" => text,
      "scan" => @facts
    }
  end

  defp observe(stream, kind, data) do
    obs = %Observation{
      source_id: stream.source_id,
      generation: stream.generation,
      sequence: stream.sequence + 1,
      kind: kind,
      data: data
    }

    case Jarvis.ingest(stream.server, obs) do
      :ok -> {:ok, %{stream | sequence: obs.sequence}}
      error -> error
    end
  end

  defp response(refs) do
    %{
      "summary" => %{
        "text" => "The sampled source defines a return value.",
        "evidence_refs" => refs
      },
      "hypotheses" => [],
      "questions" => []
    }
  end

  defp route do
    %Route{
      id: "mock",
      mode: :test,
      destination: "in-process fixture",
      account: "fixture",
      qualified?: true,
      structured?: true,
      client:
        Inference.Client.new!(
          adapter: Inference.Adapters.Mock,
          model: "fixture",
          adapter_opts: [response_object: response("e1")]
        )
    }
  end

  defp await(fun, attempts \\ 200)
  defp await(_, 0), do: flunk("work sample did not reach expected state")

  defp await(fun, attempts) do
    if fun.(),
      do: :ok,
      else:
        (
          Process.sleep(10)
          await(fun, attempts - 1)
        )
  end

  defp source(server) do
    assert {:ok, stream} = Stream.open(server, "desktop", "work")
    assert {:ok, stream} = Stream.sample(stream, :active)

    assert {:ok, stream} =
             observe(stream, :application, %{project_id: "work", application: "code"})

    stream
  end

  test "work samples admit only matching active source and fingerprint; same counts can change evidence" do
    server = start_supervised!({Jarvis, sources: ["desktop"], projects: ["work", "other"]})
    assert {:ok, stream} = Stream.open(server, "desktop", "work")
    assert {:ok, stream} = Stream.sample(stream, :active)
    data = %{project_id: "work", sample: sample("def value, do: 1")}
    assert {:error, :work_source_not_active} = observe(stream, :work_sample, data)

    assert {:ok, stream} =
             observe(stream, :application, %{project_id: "work", application: "code"})

    assert {:error, :invalid_observation} =
             observe(stream, :work_sample, %{
               data
               | sample: Map.put(data.sample, "text", "forged")
             })

    assert {:ok, stream} = observe(stream, :work_sample, data)
    assert {:ok, first} = Jarvis.world_model(server, "work")
    assert length(first["work_samples"]) == 1
    assert {:ok, stream} = observe(stream, :work_sample, data)
    assert {:ok, same} = Jarvis.world_model(server, "work")
    assert same["work_samples"] == first["work_samples"]

    assert {:ok, _} =
             observe(stream, :work_sample, %{
               project_id: "work",
               sample: sample("def value, do: 2")
             })

    assert {:ok, changed} = Jarvis.world_model(server, "work")
    assert length(changed["work_samples"]) == 2
    assert changed["interpretations"] == []
    assert {:ok, %{"work_samples" => []}} = Jarvis.world_model(server, "other")
  end

  test "checkout change evidence does not require invented application identity" do
    server = start_supervised!({Jarvis, sources: ["desktop"], projects: ["work"]})
    assert {:ok, stream} = Stream.open(server, "desktop", "work")
    assert {:ok, stream} = Stream.sample(stream, :active)
    sample = sample("-old\n+new\n")

    sample =
      Map.merge(sample, %{
        "application" => nil,
        "representation" => "git_diff",
        "complete" => true,
        "content_sha256" => sample["revision"]
      })

    assert Observation.work_sample?(sample)
    refute Observation.work_sample?(Map.put(sample, "content_sha256", String.duplicate("a", 64)))
    refute Observation.work_sample?(Map.put(sample, "application", "code"))
    assert {:ok, _} = observe(stream, :work_sample, %{project_id: "work", sample: sample})
    assert {:ok, view} = Jarvis.world_model(server, "work")
    assert length(view["work_samples"]) == 1
  end

  test "checkout status refreshes independently of unchanged resource content" do
    server = start_supervised!({Jarvis, sources: ["desktop"], projects: ["work", "other"]})
    assert {:ok, stream} = Stream.open(server, "desktop", "work")
    assert {:ok, stream} = Stream.sample(stream, :active)

    assert {:error, :work_source_not_active} =
             observe(stream, :project_status, %{project_id: "other", facts: @facts})

    assert {:ok, stream} = observe(stream, :project_status, %{project_id: "work", facts: @facts})
    sample = sample("-old\n+new\n")

    sample =
      Map.merge(sample, %{
        "application" => nil,
        "representation" => "git_diff",
        "complete" => true,
        "content_sha256" => sample["revision"]
      })

    assert {:ok, stream} = observe(stream, :work_sample, %{project_id: "work", sample: sample})
    changed_facts = Map.put(@facts, "modified", 2)

    assert {:ok, stream} =
             observe(stream, :work_sample, %{
               project_id: "work",
               sample: %{sample | "scan" => changed_facts}
             })

    assert {:ok, view} = Jarvis.world_model(server, "work")
    assert length(view["work_samples"]) == 1

    assert {:ok, _} =
             observe(stream, :project_status, %{
               project_id: "work",
               facts: Map.put(@facts, "modified", 0)
             })

    assert {:ok, recall} = Jarvis.recall(server, "work")
    assert get_in(recall, ["facts", "scan", "modified"]) == 0
  end

  test "prior accepted summary remains qualified and cites the two original work revisions" do
    ledger = Ledger.new() |> Ledger.enroll("work")
    ledger = Knowledge.record_work(ledger, "work", sample("def value, do: 1"), "desktop", @now)
    [first] = ledger["work_samples"]
    context = Knowledge.work_context(first, ledger)
    assert {:ok, ledger} = Knowledge.start(ledger, context, route(), @now)
    assert {:ok, result} = Interpretation.reconcile(context, response("e1"))
    ledger = Knowledge.settle(ledger, context["id"], "accepted", result, @now)

    ledger =
      Knowledge.record_work(ledger, "work", sample("def value, do: 2"), "desktop", @now + 1)

    [second, ^first] = ledger["work_samples"]
    next = Knowledge.work_context(second, ledger)
    assert next["evidence"] == [second, first]
    assert next["prior_interpretation"]["id"] == context["id"]
    assert Interpretation.model_input(next)["prior_interpretation"]["evidence_refs"] == ["e2"]
    assert {:error, _} = Interpretation.reconcile(next, response("e1"))
    assert {:ok, comparison} = Interpretation.reconcile(next, response("e1,e2"))
    assert comparison["summary"]["evidence_ids"] == [second["id"], first["id"]]
    assert {:ok, ledger} = Knowledge.start(ledger, next, route(), @now + 1)
    assert Ledger.valid?(Knowledge.settle(ledger, next["id"], "accepted", comparison, @now + 2))
  end

  test "active work starts automatically, waits for fresh consent, persists in SQLite and cancels on pause" do
    dir = Path.join(System.tmp_dir!(), "jarvis-work-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    opts = [
      store: {SQLite, Path.join(dir, "profile.db")},
      sources: ["desktop"],
      projects: ["work"],
      routes: [route()],
      test_mode: true,
      background_route: "mock"
    ]

    {:ok, server} = Jarvis.start_link(opts)

    try do
      stream = source(server)

      assert {:ok, stream} =
               observe(stream, :work_sample, %{
                 project_id: "work",
                 sample: sample("def value, do: 1")
               })

      assert :ok =
               await(fn ->
                 Enum.any?(
                   Jarvis.world_status(server)["active"],
                   &(&1["stage"] == "awaiting_source_confirmation")
                 )
               end)

      assert {:ok, _} = observe(stream, :heartbeat, %{})
      assert {:ok, view} = Jarvis.world_model(server, "work")

      assert [%{"status" => "accepted", "context" => %{"purpose" => "interpret_work"}}] =
               view["interpretations"]

      assert view["episodes"] == []
    after
      GenServer.stop(server)
    end

    {:ok, restarted} = Jarvis.start_link(opts)

    try do
      assert {:ok, view} = Jarvis.world_model(restarted, "work")
      assert length(view["work_samples"]) == 1
      assert [%{"status" => "accepted"}] = view["interpretations"]
      stream = source(restarted)

      assert {:ok, _} =
               observe(stream, :work_sample, %{
                 project_id: "work",
                 sample: sample("def value, do: 2")
               })

      # This mock supplies only e1; either it fails validation or pause cancels it. No second accepted result.
      assert :ok = Jarvis.pause(restarted)
      assert {:ok, paused} = Jarvis.world_model(restarted, "work")
      assert Enum.count(paused["interpretations"], &(&1["status"] == "accepted")) == 1
      assert :ok = Jarvis.clear_history(restarted, "work")

      assert {:ok, %{"work_samples" => [], "interpretations" => []}} =
               Jarvis.world_model(restarted, "work")
    after
      GenServer.stop(restarted)
    end
  end
end
