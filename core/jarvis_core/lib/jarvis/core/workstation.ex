defmodule Jarvis.Core.Workstation do
  @moduledoc "Closed workstation evidence vocabulary; acquisition stays outside the core."
  alias Jarvis.Core.SourceItem
  alias Jarvis.Contracts.EvidenceIdentity

  # Each lane is independently enrolled. No arbitrary command lines, raw keys,
  # form values, environment variables or terminal transcripts in this schema.
  @lanes %{
    "chrome-navigation" => "browser.navigation",
    "chrome-interaction" => "browser.interaction",
    "chrome-document" => "browser.document",
    "explorer" => "desktop.explorer",
    "notepad" => "desktop.document",
    "windows-processes" => "process.events",
    "ubuntu-processes" => "process.events",
    "windows-files" => "filesystem.events",
    "ubuntu-files" => "filesystem.events",
    "file-revisions" => "filesystem.content",
    "git" => "repository.events",
    "gh" => "repository.events",
    "runs" => "runner.events",
    "agents" => "agent.events"
  }
  @representations @lanes |> Map.values() |> Enum.uniq() |> Enum.sort()
  @common %{
    "binding" => :id,
    "environment" => :id,
    "session" => :id,
    "resource" => :id,
    "mechanism" => :id,
    "coverage" => {:enum, ~w(complete partial)}
  }
  @schemas %{
    "browser.navigation" =>
      {%{
         "operation" => {:enum, ~w(commit history_state fragment reload activate close backfill)},
         "document" => :id,
         "tab" => :id
       }, %{"url" => :url, "title" => :text, "window" => :id}},
    "browser.interaction" =>
      {%{
         "operation" => {:enum, ~w(invoke select scroll edit submit focus)},
         "document" => :id,
         "target" => :id
       }, %{"role" => :id, "label" => :text}},
    "browser.document" =>
      {%{"operation" => {:enum, ~w(snapshot revision)}, "document" => :id, "revision" => :id},
       %{"url" => :url}},
    "desktop.explorer" =>
      {%{"operation" => {:enum, ~w(navigate select invoke close)}, "window" => :id},
       %{"label" => :text, "folder" => :id, "view" => :id}},
    "desktop.document" =>
      {%{
         "operation" => {:enum, ~w(open revision save_notified close)},
         "window" => :id,
         "document" => :id
       }, %{"revision" => :id, "file" => :id}},
    "process.events" =>
      {%{
         "operation" => {:enum, ~w(start terminate exit_status)},
         "platform" => {:enum, ~w(windows wsl)},
         "native_event" => :digest,
         "pid" => :uint32,
         "image" => :digest,
         "executable" => :executable
       },
       %{
         "execution" => :digest,
         "parent_execution" => :digest,
         "cwd" => :digest,
         "directory" => :label,
         "exit_code" => :uint32,
         "signal" => :signal
       }},
    "filesystem.events" =>
      {%{
         "operation" => {:enum, ~w(create modify remove rename observed reconcile)},
         "path" => :label
       }, %{"previous_path" => :label, "revision" => :id, "size" => :nonnegative}},
    "filesystem.content" =>
      {%{"operation" => {:enum, ~w(revision)}, "path" => :label, "revision" => :digest}, %{}},
    "repository.events" =>
      {%{"operation" => {:enum, ~w(status head change pr issue ci)}, "repository" => :id},
       %{
         "head" => :id,
         "branch" => :text,
         "dirty" => :boolean,
         "object" => :id,
         "state" => {:enum, ~w(OPEN CLOSED MERGED)},
         "outcome" => {:enum, ~w(success failure pending unknown)}
       }},
    "runner.events" =>
      {%{
         "operation" => {:enum, ~w(start diagnostic artifact result interrupt)},
         "run" => :id,
         "tool" => :id
       },
       %{
         "outcome" => {:enum, ~w(success failure cancelled unknown)},
         "exit_code" => :integer,
         "diagnostic" => :id,
         "revision" => :id
       }},
    "agent.events" =>
      {%{
         "operation" => {:enum, ~w(open turn tool result change close import)},
         "agent" => :id,
         "turn" => :id
       },
       %{
         "tool" => :id,
         "outcome" => {:enum, ~w(success failure cancelled unknown)},
         "revision" => :id
       }}
  }

  def lanes, do: @lanes
  def representations, do: @representations
  def representation(lane), do: Map.fetch(@lanes, lane)
  def representation?(rep), do: rep in @representations

  def valid?(
        %EvidenceIdentity{
          kind: kind,
          representation: rep,
          fields: fields,
          parts: parts,
          resource: resource
        } = item,
        locator
      ) do
    with true <- kind == rep,
         {:ok, {required, optional}} <- Map.fetch(@schemas, rep),
         true <- fields?(fields, Map.merge(@common, required), optional),
         true <- fields["binding"] == locator,
         true <- resource == resource_id(locator, fields),
         true <- operation?(rep, fields),
         true <- origin?(rep, item),
         true <- parts?(rep, fields, parts) do
      true
    else
      _ -> false
    end
  end

  def valid?(_, _), do: false

  def resource_id(locator, %{"environment" => env, "resource" => resource}),
    do: SourceItem.resource_id(locator, {env, resource})

  defp operation?("browser.navigation", %{"operation" => op} = f)
       when op in ~w(commit history_state fragment reload backfill), do: Map.has_key?(f, "url")

  # An audit status is its own original. It is not a process GUID, and a
  # Windows termination without an audit record does not imply exit code 0.
  defp operation?("process.events", %{"operation" => "start"} = f),
    do:
      process_mechanism?(f) and present?(f, ["execution"]) and
        (f["platform"] == "windows" or present?(f, ["cwd"])) and
        absent?(f, ~w(exit_code signal))

  defp operation?("process.events", %{"operation" => "terminate", "platform" => "windows"} = f),
    do:
      process_mechanism?(f) and present?(f, ["execution"]) and
        absent?(f, ~w(parent_execution cwd directory exit_code signal))

  defp operation?("process.events", %{"operation" => "terminate", "platform" => "wsl"} = f),
    do:
      process_mechanism?(f) and present?(f, ~w(execution cwd)) and
        ((Map.has_key?(f, "exit_code") and f["exit_code"] <= 255 and absent?(f, ["signal"])) or
           (Map.has_key?(f, "signal") and absent?(f, ["exit_code"])))

  defp operation?("process.events", %{"operation" => "exit_status", "platform" => "windows"} = f),
    do:
      f["mechanism"] == "windows-audit" and present?(f, ["exit_code"]) and
        absent?(f, ~w(execution parent_execution cwd directory signal))

  defp operation?("process.events", _), do: false

  defp operation?("filesystem.events", %{"operation" => "rename"} = f),
    do: present?(f, ["previous_path"]) and f["path"] != f["previous_path"]

  defp operation?("filesystem.events", f), do: absent?(f, ["previous_path"])

  defp operation?("desktop.document", %{"operation" => "revision"} = f),
    do: present?(f, ["revision"])

  defp operation?("runner.events", %{"operation" => "result"} = f),
    do: present?(f, ["outcome"]) and exit_agrees?(f)

  defp operation?("runner.events", f), do: absent?(f, ~w(outcome exit_code))
  defp operation?(_, _), do: true

  defp process_mechanism?(%{"platform" => "windows", "mechanism" => "sysmon"}), do: true
  defp process_mechanism?(%{"platform" => "wsl", "mechanism" => "tetragon"}), do: true
  defp process_mechanism?(_), do: false

  # Native identities are independent of delivery positions. The same upstream
  # record after a lost HTTP response must hash to exactly the same original.
  defp origin?("process.events", %{
         upstream_key: key,
         upstream_rev: "1",
         occurred_us: time,
         time_basis: "source_utc",
         uncertainty_us: nil,
         fields: %{"native_event" => native, "session" => session, "resource" => resource} = f,
         origins: [[domain, 0, 0, {:bytes, occurrence}, from, until]]
       })
       when is_binary(occurrence) and byte_size(occurrence) == 32 do
    key == native and session == domain and from == time and
      resource == (f["execution"] || key) and f["coverage"] == "partial" and
      f["pid"] > 0 and (not Map.has_key?(f, "directory") or Map.has_key?(f, "cwd")) and
      is_integer(time) and time >= 0 and until == time + 1 and
      Base.encode16(occurrence, case: :lower) == key
  end

  defp origin?("process.events", _), do: false
  defp origin?(_, _), do: true

  defp exit_agrees?(%{"exit_code" => n, "outcome" => "success"}), do: n == 0
  defp exit_agrees?(%{"exit_code" => n, "outcome" => "failure"}), do: n != 0
  defp exit_agrees?(%{"exit_code" => _}), do: false
  defp exit_agrees?(_), do: true
  defp present?(f, keys), do: Enum.all?(keys, &Map.has_key?(f, &1))
  defp absent?(f, keys), do: Enum.all?(keys, &(not Map.has_key?(f, &1)))

  # Only explicitly selected document/file revisions have a text part. Never
  # persist incomplete bytes under the identity of a complete original.
  defp parts?("filesystem.content", %{"coverage" => "complete", "revision" => rev}, parts) do
    case parts do
      [%{bytes: bytes}] -> text?(parts) and digest(bytes) == rev
      _ -> false
    end
  end

  defp parts?("browser.document", %{"coverage" => "complete"}, parts), do: text?(parts)

  defp parts?("desktop.document", %{"operation" => "revision", "coverage" => "complete"}, parts),
    do: text?(parts)

  defp parts?("desktop.document", %{"operation" => "revision"}, _), do: false
  defp parts?(rep, _, []) when rep not in ~w(filesystem.content browser.document), do: true
  defp parts?(_, _, _), do: false

  defp text?([
         %{key: "text", media: "text/plain", fidelity: "source_text", bytes: bytes, extent: nil} =
           p
       ]),
       do:
         map_size(p) == 5 and is_binary(bytes) and byte_size(bytes) <= 16_384 and
           String.valid?(bytes)

  defp text?(_), do: false
  def digest(bytes), do: Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)

  defp fields?(f, required, optional) when is_map(f) do
    keys = Map.merge(required, optional)
    present?(f, Map.keys(required)) and Enum.all?(f, fn {k, v} -> value?(keys[k], v) end)
  end

  defp fields?(_, _, _), do: false

  defp value?(:id, v),
    do: is_binary(v) and Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_.:-]{0,127}\z/, v)

  defp value?(:digest, v), do: is_binary(v) and Regex.match?(~r/\A[0-9a-f]{64}\z/, v)

  defp value?(:text, v),
    do:
      is_binary(v) and byte_size(v) <= 2048 and String.valid?(v) and
        not String.contains?(v, <<0>>)

  defp value?(:label, v),
    do:
      value?(:text, v) and v != "" and not String.starts_with?(v, ["/", "\\"]) and
        not String.contains?(v, [":", "\\"]) and
        Enum.all?(String.split(v, "/"), &(&1 not in ["", ".", ".."]))

  defp value?(:url, v) when is_binary(v) and byte_size(v) <= 2048 do
    case URI.new(v) do
      {:ok, %URI{scheme: scheme, host: host, userinfo: nil, query: nil, fragment: nil}}
      when scheme in ~w(http https) and is_binary(host) ->
        true

      _ ->
        false
    end
  end

  defp value?(:executable, v),
    do:
      is_binary(v) and byte_size(v) in 1..256 and String.valid?(v) and
        not String.contains?(v, ["/", "\\", ":"]) and not Regex.match?(~r/[\x00-\x1f\x7f]/, v)

  defp value?(:signal, v),
    do: is_binary(v) and Regex.match?(~r/\ASIG[A-Z0-9+_-]{1,24}\z/, v)

  defp value?(:uint32, v), do: is_integer(v) and v in 0..4_294_967_295
  defp value?(:integer, v), do: is_integer(v) and v in -2_147_483_648..2_147_483_647
  defp value?(:nonnegative, v), do: is_integer(v) and v in 0..9_223_372_036_854_775_807
  defp value?(:boolean, v), do: is_boolean(v)
  defp value?({:enum, allowed}, v), do: v in allowed
  defp value?(_, _), do: false
end
