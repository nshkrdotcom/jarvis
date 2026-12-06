defmodule Jarvis.Cognition do
  @moduledoc """
  An explicit disabled-state facade for the future cognitive subsystem.
  The deterministic runtime has no dependency on inference availability.
  """
  @spec status() :: :disabled
  def status, do: :disabled

  @spec submit(term()) :: {:error, :inference_disabled}
  def submit(_request), do: {:error, :inference_disabled}
end
