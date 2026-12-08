defmodule Jarvis.Capability do
  @moduledoc "Closed, versioned capability catalog. A catalog entry never grants authority."
  alias Jarvis.Contract
  @enforce_keys [:id, :version, :effect, :input_fields]
  defstruct @enforce_keys
  @type t :: %__MODULE__{}

  @catalog [
    {"project.scan", 1, :read_only, ~w(project_id)},
    {"resource.read", 1, :read_only, ~w(project_id resource_id revision)},
    {"checkpoint.save", 1, :internal_write, ~w(project_id text)},
    {"reminder.create", 1, :internal_write, ~w(project_id label due_at_ms timezone)},
    {"notification.show", 1, :scheduler_only, ~w(reminder_id)},
    {"workflow.draft", 1, :internal_write, ~w(project_id recipe)},
    {"project.verify", 0, :simulation, ~w(project_id)}
  ]

  def catalog do
    Enum.map(@catalog, fn {id, v, effect, fields} ->
      %__MODULE__{id: id, version: v, effect: effect, input_fields: fields}
    end)
  end

  def lookup(id), do: find(id, nil)
  def lookup(id, version), do: find(id, version)

  defp find(id, v) do
    case Enum.find(catalog(), &(&1.id == id and (is_nil(v) or &1.version == v))) do
      nil -> {:error, :unknown_capability}
      cap -> {:ok, cap}
    end
  end

  def validate(id, version, args, project) do
    with {:ok, cap} <- lookup(id, version),
         true <- Contract.keys?(args, cap.input_fields) || {:error, :invalid_arguments},
         true <-
           (args["project_id"] == project and Contract.id?(project)) || {:error, :invalid_project},
         :ok <- validate_fields(id, args) do
      :ok
    end
  end

  defp validate_fields(id, _) when id in ["project.scan", "project.verify"], do: :ok

  defp validate_fields("resource.read", %{"resource_id" => id, "revision" => revision}),
    do: valid(Contract.id?(id) and Contract.sequence?(revision))

  defp validate_fields("checkpoint.save", %{"text" => text}),
    do: valid(Contract.text?(text, 2048))

  defp validate_fields("reminder.create", %{
         "label" => label,
         "due_at_ms" => due,
         "timezone" => zone
       }),
       do:
         valid(Contract.text?(label, 256) and Contract.utc_ms?(due) and Contract.text?(zone, 80))

  defp validate_fields("workflow.draft", %{"recipe" => recipe}), do: valid(is_map(recipe))
  defp validate_fields(_, _), do: {:error, :not_user_dispatchable}
  defp valid(true), do: :ok
  defp valid(false), do: {:error, :invalid_arguments}
end
