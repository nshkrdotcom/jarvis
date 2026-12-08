defmodule Jarvis.Episode do
  @moduledoc """
  A bounded interval of observed project focus, not a claim of work or intent.
  Times are runtime-local monotonic milliseconds, not wall-clock timestamps.
  """
  @enforce_keys [:source_id, :project_id, :started_at_ms, :ended_at_ms, :reason]
  defstruct @enforce_keys

  @type reason ::
          :workspace_changed
          | :session_inactive
          | :gap
          | :disconnect
          | :paused
          | :reconnect
          | :task_changed
          | :idle
  @type t :: %__MODULE__{
          source_id: String.t(),
          project_id: String.t(),
          started_at_ms: integer(),
          ended_at_ms: integer(),
          reason: reason()
        }

  @spec duration_ms(t()) :: non_neg_integer()
  def duration_ms(%__MODULE__{} = episode),
    do: max(0, episode.ended_at_ms - episode.started_at_ms)
end
