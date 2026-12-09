defmodule Jarvis.CheckoutSourceTest do
  use ExUnit.Case, async: true
  alias Jarvis.{Observation, Cognition.Route}
  alias Jarvis.Store.SQLite

  @facts %{
    "branch" => "main",
    "staged" => 0,
    "modified" => 0,
    "untracked" => 0,
    "conflicted" => 0
  }

  defp sample(commit, parent, text) do
    digest = Base.encode16(:crypto.hash(:sha256, text), case: :lower)

    %{
      "application" => nil,
      "resource_id" => "history",
      "label" => "Historical changes",
      "revision" => digest,
      "text" => text,
      "scan" => @facts,
      "representation" => "git_commit",
      "complete" => true,
      "content_sha256" => digest,
      "commit" => commit,
      "parent" => parent,
      "coverage" => %{"paths" => 1, "included" => 1, "withheld" => 0, "partial" => false}
    }
  end

  defp observe(server, gen, seq, kind, data) do
    Jarvis.ingest(server, %Observation{
      source_id: "checkout",
      generation: gen,
      sequence: seq,
      kind: kind,
      data: data
    })
  end

  defp route do
    %Route{
      id: "mock",
      mode: :test,
      destination: "fixture",
      account: "fixture",
      qualified?: true,
      structured?: true,
      client:
        Inference.Client.new!(
          adapter: Inference.Adapters.Mock,
          model: "fixture",
          adapter_opts: [
            response_object: %{
              "summary" => %{"text" => "Retry limit is 3.", "evidence_refs" => "e1"},
              "hypotheses" => [],
              "questions" => []
            }
          ]
        )
    }
  end

  defp await(server, attempts \\ 200)
  defp await(_, 0), do: flunk("independent interpretation did not settle")

  defp await(server, attempts) do
    {:ok, view} = Jarvis.world_model(server, "work")

    case Enum.find(view["interpretations"], &(&1["status"] == "accepted")) do
      nil ->
        Process.sleep(10)
        await(server, attempts - 1)

      row ->
        row
    end
  end

  test "independent committed evidence, owner fence, durable frontier and recovery" do
    dir =
      Path.join(
        System.tmp_dir!(),
        "jarvis-checkout-" <> Base.encode16(:crypto.strong_rand_bytes(8))
      )

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    opts = [
      store: {SQLite, Path.join(dir, "profile.db")},
      sources: ["desktop", "checkout"],
      checkout_source: "checkout",
      projects: ["work", "other"],
      routes: [route()],
      test_mode: true,
      background_route: "mock"
    ]

    commit = String.duplicate("a", 40)

    data = %{
      project_id: "work",
      previous: nil,
      sample: sample(commit, nil, "def retry_limit, do: 3")
    }

    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert {:error, :checkout_owner_required} = Jarvis.connect_source(server, "checkout")
      assert :ok = Jarvis.configure_checkout(server, ["work"])
      assert {:ok, gen} = Jarvis.connect_source(server, "checkout")

      assert {:error, :checkout_owner_required} =
               Task.async(fn -> Jarvis.connect_source(server, "checkout") end) |> Task.await()

      assert {:error, :checkout_source_not_authorized} =
               observe(server, gen, 1, :checkout_commit, %{data | project_id: "other"})

      assert {:error, :checkout_source_not_authorized} =
               observe(server, gen, 2, :checkout_commit, data)

      assert {:error, :checkout_source_not_authorized} =
               observe(server, gen, 1, :session, %{state: :active})

      assert :ok = observe(server, gen, 1, :checkout_commit, data)
      assert {:ok, ^commit} = Jarvis.checkout_frontier(server, "work")

      assert {:error, :checkout_frontier_changed} =
               observe(server, gen, 2, :checkout_commit, data)

      row = await(server)
      assert row["context"]["purpose"] == "interpret_work"
      refute Jarvis.snapshot(server).sources["desktop"].connected?
      assert :ok = Jarvis.configure_checkout(server, [])
      assert {:error, _} = observe(server, gen, 2, :heartbeat, %{})
      assert {:ok, view} = Jarvis.world_model(server, "work")
      assert length(view["interpretations"]) == 1
    after
      GenServer.stop(server)
    end

    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert {:ok, ^commit} = Jarvis.checkout_frontier(server, "work")
      assert :ok = Jarvis.configure_checkout(server, ["work"])
      assert {:ok, gen} = Jarvis.connect_source(server, "checkout")
      assert :ok = observe(server, gen, 1, :heartbeat, %{})
      assert {:ok, view} = Jarvis.world_model(server, "work")
      assert [%{"status" => "accepted"}] = view["interpretations"]
      assert :ok = Jarvis.pause(server)
      assert :ok = Jarvis.clear_history(server, "work")
      assert {:ok, ^commit} = Jarvis.checkout_frontier(server, "work")

      assert {:ok, %{"work_samples" => [], "interpretations" => []}} =
               Jarvis.world_model(server, "work")
    after
      GenServer.stop(server)
    end
  end
end
