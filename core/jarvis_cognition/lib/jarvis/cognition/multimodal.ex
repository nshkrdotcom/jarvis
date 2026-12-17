defmodule Jarvis.Cognition.Multimodal do
  @moduledoc "Qualification boundary for local, typed image and audio inference."
  alias Jarvis.Cognition.Route
  @operations [:vision, :transcribe]

  def execute(
        %Route{mode: :local, qualified?: true} = route,
        operation,
        _packet,
        permit,
        _observe
      )
      when operation in @operations and is_function(permit, 0) do
    with :ok <- Route.validate(route), true <- permit.() do
      # Deferred integration requirement: qualify actual modality, digest and context limits; use
      # existing Inference adapter and ModelExecution issue/return observer.
      {:error, :multimodal_not_implemented}
    else
      _ -> {:error, :denied}
    end
  end

  def execute(_, _, _, _, _), do: {:error, :denied}
end
