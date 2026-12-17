defmodule Jarvis.Journal.Continuity do
  @moduledoc "Evidence-backed work episodes and owner-visible resumption."

  # TODO(sprint): derive resource linkage from explicit enrollment plus an exact
  # retained workspace/resource identity; never link using title or timestamp.
  def associate(_p, _scope, _grants, _left, _right), do: {:error, :unproven_identity}

  # TODO(sprint): compute current/interrupted work from existing task revisions,
  # measured focus and gaps, respecting each purpose grant. Do not declare
  # completion absent a supported result. Reopen the exact source references.
  def current(_p, _scope, _grants), do: {:error, :continuity_not_implemented}
end
