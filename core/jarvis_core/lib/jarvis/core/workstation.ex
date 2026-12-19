defmodule Jarvis.Core.Workstation do
  @moduledoc "Process and filesystem observation semantics; collector identity is provenance, not policy."
  alias Jarvis.Core.SourceItem
  alias Jarvis.Contracts.EvidenceIdentity

  @common %{
    "binding" => :id,
    "environment" => :id,
    "session" => :id,
    "resource" => :id,
    "mechanism" => :id,
    "coverage" => {:enum, ~w(complete partial)}
  }
  @schemas %{
    "process.events" =>
      {%{
         "operation" => {:enum, ~w(start terminate exit_status)},
         "platform" => {:enum, ~w(windows wsl linux)},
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
       }, %{"previous_path" => :label, "revision" => :id, "size" => :nonnegative}}
  }

  def representation?(rep), do: Map.has_key?(@schemas, rep)

  def signal?(v), do: is_binary(v) and Regex.match?(~r/\ASIG[A-Z0-9+_-]{1,24}\z/, v)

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
         true <- parts == [] do
      true
    else
      _ -> false
    end
  end

  def valid?(_, _), do: false

  def resource_id(locator, %{"environment" => env, "resource" => resource}),
    do: SourceItem.resource_id(locator, {env, resource})

  # An audit status is its own original. It is not a process GUID, and a
  # Windows termination without an audit record does not imply exit code 0.
  defp operation?("process.events", %{"operation" => "start"} = f),
    do:
      present?(f, ["execution"]) and
        (f["platform"] == "windows" or present?(f, ["cwd"])) and
        absent?(f, ~w(exit_code signal))

  defp operation?("process.events", %{"operation" => "terminate", "platform" => "windows"} = f),
    do:
      present?(f, ["execution"]) and
        absent?(f, ~w(parent_execution cwd directory exit_code signal))

  defp operation?("process.events", %{"operation" => "terminate", "platform" => platform} = f)
       when platform in ~w(wsl linux),
       do:
         present?(f, ~w(execution cwd)) and
           ((Map.has_key?(f, "exit_code") and f["exit_code"] <= 255 and absent?(f, ["signal"])) or
              (Map.has_key?(f, "signal") and absent?(f, ["exit_code"])))

  defp operation?("process.events", %{"operation" => "exit_status", "platform" => "windows"} = f),
    do:
      present?(f, ["exit_code"]) and
        absent?(f, ~w(execution parent_execution cwd directory signal))

  defp operation?("process.events", _), do: false

  defp operation?("filesystem.events", %{"operation" => "rename"} = f),
    do: present?(f, ["previous_path"]) and f["path"] != f["previous_path"]

  defp operation?("filesystem.events", f), do: absent?(f, ["previous_path"])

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

  defp origin?("filesystem.events", %{
         upstream_key: key,
         upstream_rev: "1",
         occurred_us: time,
         time_basis: basis,
         fields: %{"session" => session},
         origins: [[session, 0, 0, {:bytes, occurrence}, time, stop]]
       })
       when is_binary(key) and is_binary(occurrence) and is_integer(time) do
    basis in ~w(source_utc observed_by_host) and time >= 0 and stop == time + 1 and
      Regex.match?(~r/\A[0-9a-f]{32}\z/, key) and
      occurrence == :crypto.hash(:sha256, Base.decode16!(key, case: :lower))
  end

  defp origin?(_, _), do: false

  defp present?(f, keys), do: Enum.all?(keys, &Map.has_key?(f, &1))
  defp absent?(f, keys), do: Enum.all?(keys, &(not Map.has_key?(f, &1)))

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

  defp value?(:executable, v),
    do:
      is_binary(v) and byte_size(v) in 1..256 and String.valid?(v) and
        not String.contains?(v, ["/", "\\", ":"]) and not Regex.match?(~r/[\x00-\x1f\x7f]/, v)

  defp value?(:signal, v), do: signal?(v)

  defp value?(:uint32, v), do: is_integer(v) and v in 0..4_294_967_295
  defp value?(:nonnegative, v), do: is_integer(v) and v in 0..9_223_372_036_854_775_807
  defp value?({:enum, allowed}, v), do: v in allowed
  defp value?(_, _), do: false
end
