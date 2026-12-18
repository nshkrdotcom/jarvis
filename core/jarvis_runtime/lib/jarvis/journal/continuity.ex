defmodule Jarvis.Journal.Continuity do
  @moduledoc "Evidence-backed work episodes and owner-visible resumption."

  alias Jarvis.Journal.{Evidence, Retention, SQL}

  # An association is a read-time proof. No alias survives withdrawal.
  def associate(p, scope, grants, left, right) when left != right do
    p = Retention.sample(p, scope)

    SQL.snapshot(p.db, fn ->
      Evidence.fence!(p, scope)

      with {:ok, key} <- identity(p, scope, grants, left),
           {:ok, ^key} <- identity(p, scope, grants, right) do
        %{left: left, right: right, resource: key}
      else
        _ -> SQL.fail(:unproven_identity)
      end
    end)
  end

  def associate(_, _, _, _, _), do: {:error, :unproven_identity}

  defp identity(p, scope, grants, id) do
    with [[_, ^id, _, _, rep | _] = row] <-
           SQL.query(p.db, "lineage_originals", [scope, id, scope, scope]),
         {_, _} <- Evidence.descriptor(p, scope, row, grants, "owner_display"),
         %{bytes: bytes} <- Evidence.verified_part(p.db, scope, id, "fields") do
      association_key(p, scope, rep, bytes)
    else
      _ -> :unproven
    end
  end

  def association_key(p, scope, rep, bytes) do
    with domain when not is_nil(domain) <- domain(rep),
         {:ok, %{"environment" => env, "resource" => id}} when is_binary(id) <- JSON.decode(bytes),
         true <- Regex.match?(~r/\A[0-9a-f]{64}\z/, id) do
      key = :crypto.mac(:hmac, :sha256, p.secret, JSON.encode!([scope, domain, env, id]))
      {:ok, Base.encode16(key, case: :lower)}
    else
      _ -> :unproven
    end
  end

  defp domain(rep) when rep in ~w(filesystem.content filesystem.events), do: "file"

  defp domain(rep) when rep in ~w(browser.navigation browser.document browser.interaction),
    do: "document"

  defp domain(rep) when rep in ~w(repository.events runner.events agent.events),
    do: "workspace"

  defp domain("process.events"), do: "process"

  defp domain(_), do: nil

  def current(p, scope, grants) do
    request = %{
      from_us: 0,
      until_us: 9_223_372_036_854_775_807,
      actor: String.duplicate("0", 64),
      cursor: nil
    }

    with {:ok, page} <- Jarvis.Journal.Corpus.page(p, scope, grants, request) do
      {:ok,
       %{
         completion: :unknown,
         originals: Enum.map(page.records, & &1.id),
         partial: page.next != nil or page.omitted > 0
       }}
    end
  end
end
