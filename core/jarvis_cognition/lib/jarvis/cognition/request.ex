defmodule Jarvis.Cognition.Request do
  @moduledoc "Explicit, purpose-bound cognitive request. No model tools, endpoints, credentials or raw observations."
  alias Jarvis.Contract
  @enforce_keys [:id, :kind, :project_id]
  defstruct @enforce_keys ++ [route: nil, fields: nil, instruction: nil, timeout_ms: 30_000]
  @type t :: %__MODULE__{}

  def validate(%__MODULE__{} = req) do
    valid =
      valid_fields?(req) and
        (is_nil(req.instruction) or Contract.text?(req.instruction, 2048)) and
        is_integer(req.timeout_ms) and req.timeout_ms in 100..120_000

    if valid, do: :ok, else: {:error, :invalid_cognitive_request}
  end

  def validate(_), do: {:error, :invalid_cognitive_request}

  defp valid_request_fields?(req) do
    Contract.id?(req.id) and Contract.id?(req.project_id) and
      req.kind in [:brief_project, :brief_world, :draft_workflow] and
      (req.kind != :brief_world or (Contract.id?(req.route) and is_nil(req.fields))) and
      (is_nil(req.route) or Contract.id?(req.route))
  end

  defp valid_fields?(req) do
    valid_request_fields?(req) and
      (is_nil(req.fields) or
         (is_list(req.fields) and length(req.fields) <= 6 and
            Enum.all?(
              req.fields,
              &(&1 in ~w(project_id facts checkpoint last_episode reminders focus))
            ) and
            Enum.uniq(req.fields) == req.fields))
  end
end
