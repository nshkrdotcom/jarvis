defmodule Jarvis.Journal.Continuity do
  @moduledoc "Evidence-backed work episodes and owner-visible resumption."

  # Deferred integration requirement: derive resource linkage from explicit enrollment plus an exact
  # retained workspace/resource identity; never link using title or timestamp.
  def associate(_p, _scope, _grants, _left, _right), do: {:error, :unproven_identity}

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
