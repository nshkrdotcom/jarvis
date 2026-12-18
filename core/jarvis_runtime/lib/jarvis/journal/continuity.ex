defmodule Jarvis.Journal.Continuity do
  @moduledoc "Evidence-backed work episodes and owner-visible resumption."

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

  defp domain("filesystem.events"), do: "file"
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
