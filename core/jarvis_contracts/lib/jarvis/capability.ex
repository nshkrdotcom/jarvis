defmodule Jarvis.Capability do
  @moduledoc """
  A versioned description of a proposed operation, not a permission grant.
  V0 recognizes a single candidate operation and never dispatches it.
  """
  @enforce_keys [:id, :version, :effect, :input_fields]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          id: String.t(),
          version: pos_integer(),
          effect: :local_execution,
          input_fields: [atom()]
        }

  @spec lookup(term()) :: {:ok, t()} | {:error, :unknown_capability}
  def lookup("project.verify") do
    {:ok,
     %__MODULE__{
       id: "project.verify",
       version: 1,
       effect: :local_execution,
       input_fields: [:project_id]
     }}
  end

  def lookup(_), do: {:error, :unknown_capability}
end
