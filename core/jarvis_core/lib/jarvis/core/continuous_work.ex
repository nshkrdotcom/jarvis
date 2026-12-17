defmodule Jarvis.Core.ContinuousWork do
  @moduledoc "Planning boundary for deterministic, semantic and multimodal work. No IO."
  alias Jarvis.Core.CognitiveProposal

  @doc "Plan only from the frozen packet, not from model claims or wall-clock proximity."
  def plan(packet) do
    case CognitiveProposal.deterministic(packet) do
      {:ok, proposal} -> {:rule, proposal}
      :semantic -> {:semantic, packet}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "A cross-environment association must be backed by an enrolled identity map."
  def link_workspace(
        %{workspace: left, resource: resource, revision: rev},
        %{workspace: right, resource: other, revision: other_rev},
        bindings
      ) do
    if rev == other_rev and {left, resource, right, other} in bindings,
      do: {:ok, {left, resource, right, other, rev}},
      else: {:error, :unproven_identity}
  end

  def link_workspace(_, _, _), do: {:error, :unproven_identity}

  @doc "Validate OCR's coordinate/byte provenance before it enters retrieval."
  def region?(%{x: x, y: y, width: w, height: h}, %{width: fw, height: fh}) do
    Enum.all?([x, y, w, h, fw, fh], &is_integer/1) and
      x >= 0 and y >= 0 and w > 0 and h > 0 and x + w <= fw and y + h <= fh
  end

  def region?(_, _), do: false
end
