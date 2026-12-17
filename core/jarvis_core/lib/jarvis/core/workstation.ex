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
    "powershell" => "shell.events",
    "bash" => "shell.events",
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
    "shell.events" =>
      {%{
         "operation" => {:enum, ~w(open start result interrupt close)},
         "shell" => {:enum, ~w(powershell bash)},
         "cwd" => :id
       },
       %{
         "run" => :id,
         "tool" =>
           {:enum, ~w(git gh mix cargo cmake ninja msbuild dotnet npm python node wsl other)},
         "outcome" => {:enum, ~w(success failure cancelled unknown)},
         "exit_code" => :integer,
         "parent_session" => :id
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
        },
        locator
      ) do
    with true <- kind == rep,
         {:ok, {required, optional}} <- Map.fetch(@schemas, rep),
         true <- fields?(fields, Map.merge(@common, required), optional),
         true <- fields["binding"] == locator,
         true <- resource == resource_id(locator, fields),
         true <- operation?(rep, fields),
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

  defp operation?("shell.events", %{"operation" => "start"} = f),
    do: present?(f, ~w(run tool)) and absent?(f, ~w(exit_code outcome))

  defp operation?("shell.events", %{"operation" => "result"} = f),
    do: present?(f, ~w(run outcome)) and exit_agrees?(f)

  defp operation?("shell.events", %{"operation" => "interrupt"} = f),
    do: present?(f, ~w(run)) and absent?(f, ~w(exit_code outcome))

  defp operation?("shell.events", f), do: absent?(f, ~w(run exit_code outcome tool))

  defp operation?("filesystem.events", %{"operation" => "rename"} = f),
    do: present?(f, ["previous_path"]) and f["path"] != f["previous_path"]

  defp operation?("filesystem.events", f), do: absent?(f, ["previous_path"])

  defp operation?("desktop.document", %{"operation" => "revision"} = f),
    do: present?(f, ["revision"])

  defp operation?("runner.events", %{"operation" => "result"} = f),
    do: present?(f, ["outcome"]) and exit_agrees?(f)

  defp operation?("runner.events", f), do: absent?(f, ~w(outcome exit_code))
  defp operation?(_, _), do: true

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

  defp value?(:integer, v), do: is_integer(v) and v in -2_147_483_648..2_147_483_647
  defp value?(:nonnegative, v), do: is_integer(v) and v in 0..9_223_372_036_854_775_807
  defp value?(:boolean, v), do: is_boolean(v)
  defp value?({:enum, allowed}, v), do: v in allowed
  defp value?(_, _), do: false
end
