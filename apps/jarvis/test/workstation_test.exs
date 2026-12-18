defmodule Jarvis.WorkstationTest do
  use ExUnit.Case, async: true
  alias Jarvis.Contracts.EvidenceIdentity
  alias Jarvis.Core.{SourceItem, Workstation}
  alias Jarvis.Journal
  alias Jarvis.Journal.{Corpus, Database}

  @scope "desktop"
  @actor String.duplicate("a", 64)
  @text "fixture document revision"

  defp cases do
    [
      {"chrome-navigation",
       %{
         "operation" => "commit",
         "document" => "doc-1",
         "tab" => "tab-1",
         "url" => "https://example.test/docs"
       }, nil},
      {"chrome-interaction",
       %{
         "operation" => "invoke",
         "document" => "doc-1",
         "target" => "button-1",
         "role" => "button"
       }, nil},
      {"chrome-document", %{"operation" => "snapshot", "document" => "doc-1", "revision" => "r1"},
       @text},
      {"explorer", %{"operation" => "navigate", "window" => "window-1", "folder" => "folder-1"},
       nil},
      {"notepad",
       %{
         "operation" => "revision",
         "window" => "window-2",
         "document" => "doc-2",
         "revision" => "r1"
       }, @text},
      {"windows-processes",
       %{
         "operation" => "start",
         "platform" => "windows",
         "mechanism" => "sysmon",
         "execution" => Workstation.digest("win-execution"),
         "cwd" => Workstation.digest("project"),
         "pid" => 1234,
         "image" => Workstation.digest("git.exe"),
         "executable" => "git.exe"
       }, nil},
      {"ubuntu-processes",
       %{
         "operation" => "terminate",
         "platform" => "wsl",
         "mechanism" => "tetragon",
         "execution" => Workstation.digest("linux-execution"),
         "cwd" => Workstation.digest("project"),
         "pid" => 2345,
         "image" => Workstation.digest("git"),
         "executable" => "git",
         "exit_code" => 37
       }, nil},
      {"windows-files",
       %{"operation" => "rename", "path" => "new.txt", "previous_path" => "old.txt"}, nil},
      {"ubuntu-files", %{"operation" => "modify", "path" => "lib/sample.ex"}, nil},
      {"file-revisions",
       %{
         "operation" => "revision",
         "path" => "sample.txt",
         "revision" => Workstation.digest(@text)
       }, @text},
      {"git",
       %{
         "operation" => "status",
         "repository" => "repo-1",
         "head" => String.duplicate("a", 40),
         "branch" => "main",
         "dirty" => true
       }, nil},
      {"gh",
       %{
         "operation" => "pr",
         "repository" => "repo-1",
         "object" => "pr-1",
         "outcome" => "pending"
       }, nil},
      {"runs",
       %{
         "operation" => "result",
         "run" => "run-2",
         "tool" => "mix",
         "outcome" => "failure",
         "exit_code" => 1
       }, nil},
      {"agents",
       %{"operation" => "result", "agent" => "codex", "turn" => "turn-1", "outcome" => "success"},
       nil}
    ]
  end

  defp descriptor(lane) do
    {:ok, rep} = Workstation.representation(lane)

    %{
      stream: {@scope, lane, "main"},
      adapter: "workstation",
      locator: lane,
      representation: rep,
      policy_rev: 1,
      scope_epoch: 1,
      rules:
        JSON.encode!(
          for purpose <- ~w(capture retain owner_display index extract),
              do: %{"purpose" => purpose, "locator" => lane, "representation" => rep}
        )
    }
  end

  defp item(lane, values, text, pos) do
    d = descriptor(lane)

    fields =
      Map.merge(
        %{
          "binding" => lane,
          "environment" =>
            if(lane in ~w(ubuntu-processes ubuntu-files), do: "ubuntu", else: "windows"),
          "session" => "fixture-session",
          "resource" => Workstation.digest("resource-1"),
          "mechanism" => "fixture",
          "coverage" => "complete"
        },
        values
      )

    process? = d.representation == "process.events"
    native = Workstation.digest("fixture-#{pos}")

    fields =
      if process? do
        Map.merge(fields, %{
          "native_event" => native,
          "resource" => fields["execution"] || native,
          "coverage" => "partial"
        })
      else
        fields
      end

    %EvidenceIdentity{
      kind: d.representation,
      schema: 1,
      representation: d.representation,
      resource: Workstation.resource_id(lane, fields),
      upstream_key: if(process?, do: native, else: "fixture-#{pos}"),
      upstream_rev: "1",
      occurred_us: pos,
      time_basis: "source_utc",
      uncertainty_us: nil,
      origins:
        if(process?,
          do: [
            [
              "fixture-session",
              0,
              0,
              {:bytes, Base.decode16!(native, case: :lower)},
              pos,
              pos + 1
            ]
          ],
          else: [["fixture-session", 1, 1, nil, pos, pos + 1]]
        ),
      fields: fields,
      parts:
        if(text,
          do: [
            %{key: "text", media: "text/plain", fidelity: "source_text", bytes: text, extent: nil}
          ],
          else: []
        )
    }
  end

  defp collect(p, grants, cursor \\ nil, acc \\ []) do
    assert {:ok, page} =
             Corpus.page(p, @scope, grants, %{
               from_us: 0,
               until_us: 100,
               actor: @actor,
               cursor: cursor
             })

    if page.next,
      do: collect(p, grants, page.next, acc ++ page.records),
      else: acc ++ page.records
  end

  @tag :tmp_dir
  test "all workstation lanes admit, replay and export exact evidence without inference", %{
    tmp_dir: dir
  } do
    [primary | extra] = Enum.map(cases(), fn {lane, _, _} -> descriptor(lane) end)

    p =
      Map.merge(primary, %{
        profile: "p",
        store: "s",
        guard: "g",
        revision: 1,
        digest: :crypto.strong_rand_bytes(32),
        secret: :crypto.strong_rand_bytes(32),
        limits: Jarvis.Contracts.ProfileLimits.defaults(),
        available_bytes: fn -> {:ok, 4_294_967_296} end,
        db: nil,
        additional_streams: extra
      })

    path = Path.join(dir, "journal.db")
    assert :ok = Database.create(path, p)
    on_exit(fn -> assert :ok = Database.seal(path) end)
    db = start_supervised!(%{id: Database, type: :supervisor, start: {Database, :open, [path]}})
    assert {:ok, p} = Journal.boot(%{p | db: db})
    assert {:ok, _} = Journal.arm(p)

    grants =
      Map.new(Journal.streams(p), fn {key, _} -> {key, %{retain: true, owner_display: true}} end)

    ids =
      for {{lane, values, text}, n} <- Enum.with_index(cases(), 1) do
        stream = Journal.streams(p)[descriptor(lane).stream]
        assert {:ok, %{generation: gen, next_seq: 1}} = Journal.handoff(stream)
        ev = item(lane, values, text, n)
        deadline = System.monotonic_time(:millisecond) + 5_000

        assert {:ok, %{dispositions: [%{artifact: id}], next_seq: 2}} =
                 Journal.admit(stream, gen, 1, nil, "one", [ev], n, deadline)

        assert {:ok, %{dispositions: [%{artifact: ^id}], next_seq: 2}} =
                 Journal.admit(stream, gen, 1, nil, "one", [ev], n, deadline)

        if lane in ~w(windows-processes ubuntu-processes) do
          assert {:ok, %{dispositions: [%{artifact: ^id, status: :duplicate}], next_seq: 3}} =
                   Journal.admit(stream, gen, 2, "one", "two", [ev], n + 1, deadline)
        end

        id
      end

    rows = collect(p, grants)
    [nav, click, _, explorer | _] = ids
    assert {:ok, %{resource: key}} = Journal.Continuity.associate(p, @scope, grants, nav, click)
    assert Enum.find(rows, &(&1.id == nav)).association == key
    assert {:error, :unproven_identity} = Journal.Continuity.associate(p, @scope, %{}, nav, click)

    assert {:error, :unproven_identity} =
             Journal.Continuity.associate(p, @scope, grants, nav, explorer)

    assert Enum.sort(Enum.map(rows, & &1.id)) == Enum.sort(ids)

    assert 3 ==
             Enum.count(rows, fn row ->
               Enum.any?(
                 row.parts,
                 &(&1.key == "text" and Base.decode64!(&1.bytes_base64) == @text)
               )
             end)

    assert [] == collect(p, %{})
    stop_supervised!(Database)
    assert :ok = Database.seal(path)
    db = start_supervised!(%{id: Database, type: :supervisor, start: {Database, :open, [path]}})
    assert {:ok, p} = Journal.boot(%{p | db: db})
    assert {:ok, _} = Journal.arm(p)
    assert Enum.sort(Enum.map(collect(p, grants), & &1.id)) == Enum.sort(ids)
  end

  test "typed records reject raw input, unsafe URL components, false outcomes and forged revision identity" do
    {lane, values, text} = hd(cases())
    e = item(lane, values, text, 1)
    assert SourceItem.valid?(e, descriptor(lane))

    refute SourceItem.valid?(
             put_in(e.fields["url"], "https://example.test/?token=fixture"),
             descriptor(lane)
           )

    refute SourceItem.valid?(put_in(e.fields["keycode"], 65), descriptor(lane))
    refute SourceItem.valid?(%{e | resource: "other"}, descriptor(lane))

    {lane, fields, text} = Enum.find(cases(), fn {lane, _, _} -> lane == "ubuntu-processes" end)
    e = item(lane, fields, text, 2)
    assert SourceItem.valid?(e, descriptor(lane))
    refute SourceItem.valid?(put_in(e.fields["arguments"], "private"), descriptor(lane))
    refute SourceItem.valid?(put_in(e.fields["signal"], "SIGTERM"), descriptor(lane))
    refute SourceItem.valid?(put_in(e.fields["exit_code"], 256), descriptor(lane))
    refute SourceItem.valid?(%{e | upstream_key: "forged"}, descriptor(lane))

    refute SourceItem.valid?(
             %{e | origins: [["fixture-session", 2, 2, nil, 2, 3]]},
             descriptor(lane)
           )

    e =
      item(
        "file-revisions",
        %{
          "operation" => "revision",
          "path" => "sample.txt",
          "revision" => Workstation.digest("wrong")
        },
        @text,
        3
      )

    refute SourceItem.valid?(e, descriptor("file-revisions"))
  end
end
