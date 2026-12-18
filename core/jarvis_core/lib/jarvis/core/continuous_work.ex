defmodule Jarvis.Core.ContinuousWork do
  @moduledoc "Planning boundary for deterministic and semantic work. No IO."
  alias Jarvis.Core.CognitiveProposal

  @doc "Plan only from the frozen packet, not from model claims or wall-clock proximity."
  def plan(packet) do
    case CognitiveProposal.deterministic(packet) do
      {:ok, proposal} -> {:rule, proposal}
      :semantic -> {:semantic, packet}
      {:error, reason} -> {:error, reason}
    end
  end
end
