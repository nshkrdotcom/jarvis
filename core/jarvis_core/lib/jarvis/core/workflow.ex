defmodule Jarvis.Core.Workflow do
  @moduledoc "Closed linear recipes. Resolve all arguments before approval; only stable project references are allowed in v1."
  alias Jarvis.{Capability, Contract}
  @eligible ~w(project.scan checkpoint.save reminder.create project.verify)
  @input_schema %{"type" => "object", "properties" => %{}, "additionalProperties" => false}

  def validate(recipe, project) do
    with true <-
           (Contract.keys?(recipe, ~w(title steps)) or
              (Contract.keys?(recipe, ~w(title steps trigger input_schema)) and
                 recipe["trigger"] == "manual" and recipe["input_schema"] == @input_schema)) ||
             {:error, :invalid_recipe},
         true <- Contract.text?(recipe["title"], 120) || {:error, :invalid_title},
         steps when is_list(steps) <- recipe["steps"],
         true <- length(steps) in 1..8 || {:error, :invalid_step_count},
         {:ok, resolved} <- resolve(steps, project) do
      {:ok,
       %{
         "title" => recipe["title"],
         "steps" => resolved,
         "trigger" => "manual",
         "input_schema" => @input_schema
       }}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_recipe}
    end
  end

  def resolve(steps, project) do
    steps
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {step, index}, {:ok, acc} ->
      with true <- Contract.keys?(step, ~w(capability version args)) || {:error, :invalid_step},
           true <- step["capability"] in @eligible || {:error, :unknown_capability},
           args when is_map(args) and not is_struct(args) <- step["args"],
           {:ok, args} <- resolve_project(args, index, project),
           :ok <- Capability.validate(step["capability"], step["version"], args, project) do
        {:cont, {:ok, [Map.put(step, "args", args) | acc]}}
      else
        {:error, _} = error -> {:halt, error}
        _ -> {:halt, {:error, :invalid_step}}
      end
    end)
    |> case do
      {:ok, steps} -> {:ok, Enum.reverse(steps)}
      error -> error
    end
  end

  defp resolve_project(
         %{"project_id" => %{"step" => index, "field" => "project_id"} = ref} = args,
         current,
         project
       )
       when is_integer(index) and index >= 0 and index < current and map_size(ref) == 2,
       do: {:ok, Map.put(args, "project_id", project)}

  defp resolve_project(args, _, _), do: {:ok, args}

  def schema(allowed \\ @eligible) do
    %{
      "type" => "object",
      "additionalProperties" => false,
      "required" => ~w(title steps),
      "properties" => %{
        "title" => %{"type" => "string", "maxLength" => 120},
        "steps" => %{
          "type" => "array",
          "minItems" => 1,
          "maxItems" => 8,
          "items" => %{
            "oneOf" => Enum.filter(@eligible, &(&1 in allowed)) |> Enum.map(&step_schema/1)
          }
        }
      }
    }
  end

  defp step_schema(id) do
    {:ok, cap} = Capability.lookup(id)

    args =
      Map.new(cap.input_fields, fn key ->
        value =
          case key do
            "due_at_ms" -> %{"type" => "integer", "minimum" => 0}
            "text" -> %{"type" => "string", "maxLength" => 2048}
            "label" -> %{"type" => "string", "maxLength" => 256}
            _ -> %{"type" => "string", "maxLength" => 80}
          end

        {key, value}
      end)

    %{
      "type" => "object",
      "additionalProperties" => false,
      "required" => ~w(capability version args),
      "properties" => %{
        "capability" => %{"const" => id},
        "version" => %{"const" => cap.version},
        "args" => %{
          "type" => "object",
          "additionalProperties" => false,
          "required" => cap.input_fields,
          "properties" => args
        }
      }
    }
  end
end
