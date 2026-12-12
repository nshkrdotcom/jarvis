defmodule Jarvis.Core.WorldModel.VisualSelection do
  @moduledoc """
  Metadata-only boundary for an explicitly selected host image. No pixel data,
  paths, capture, storage, or inference authority. The host is responsible for
  decoding, minimizing and displaying the exact image before confirmation.
  """
  alias Jarvis.Contract
  alias Jarvis.Core.World
  alias Jarvis.Core.WorldModel.{Intent, ResourceHistory}

  @ttl_ms 30_000
  @max_bytes 2_097_152
  @max_dimension 2048

  @doc "Validate a host-supplied descriptor; this is not a PNG decoder."
  def validate(descriptor) do
    if valid_descriptor_fields?(descriptor) and descriptor["height"] in 1..@max_dimension and
         is_integer(descriptor["bytes"]) and descriptor["bytes"] in 1..@max_bytes do
      :ok
    else
      {:error, :invalid_visual_descriptor}
    end
  end

  @doc "Host-side byte binding check; dimensions and decoded content remain host responsibilities."
  def matches_image?(descriptor, bytes) do
    validate(descriptor) == :ok and is_binary(bytes) and
      byte_size(bytes) == descriptor["bytes"] and
      Base.encode16(:crypto.hash(:sha256, bytes), case: :lower) == descriptor["sha256"]
  end

  defp digest?(value) when is_binary(value) and byte_size(value) == 64,
    do: Regex.match?(~r/\A[0-9a-f]{64}\z/, value)

  defp digest?(_), do: false

  @doc false
  def binding(world, ledger, source, generation, project) do
    with true <- world.mode == :running,
         true <- MapSet.member?(world.projects, project),
         true <- Contract.id?(source) and Contract.id?(generation),
         %{generation: ^generation, project_id: ^project, session: :active, engaged: true} =
           stream <- world.streams[source],
         true <- current_resource?(ledger, project, stream.resource) do
      {:ok,
       %{
         source: World.semantic_source(stream),
         semantic_sequence: stream.semantic_sequence,
         task_context: Intent.context(ledger, project)
       }}
    else
      _ -> {:error, :visual_source_not_current}
    end
  end

  defp current_resource?(_, _, nil), do: true

  defp current_resource?(ledger, project, {id, revision}),
    do: ResourceHistory.current?(ledger, project, id, revision)

  @doc false
  def prepare(id, source, generation, project, descriptor, binding, now) do
    context = binding.task_context

    preview = %{
      "id" => id,
      "source_id" => source,
      "generation" => generation,
      "project_id" => project,
      "image" => descriptor,
      "task_id" => get_in(context, ["task", "id"]),
      "task_revision" => get_in(context, ["task", "revision"]),
      "resource" => resource(binding.source.resource),
      "purpose" => "selected_visual_context",
      "dispatchable" => false,
      "ttl_ms" => @ttl_ms
    }

    %{
      public: Map.put(preview, "digest", Contract.digest({preview, binding})),
      binding: binding,
      expires: now + @ttl_ms
    }
  end

  defp resource(nil), do: nil
  defp resource({id, revision}), do: %{"id" => id, "revision" => revision}

  @doc false
  def current?(entry, world, ledger, now) do
    p = entry.public

    now < entry.expires and
      binding(world, ledger, p["source_id"], p["generation"], p["project_id"]) ==
        {:ok, entry.binding}
  end

  defp valid_descriptor_fields?(descriptor) do
    Contract.keys?(descriptor, ~w(sha256 media_type width height bytes)) and
      descriptor["media_type"] == "image/png" and digest?(descriptor["sha256"]) and
      is_integer(descriptor["width"]) and descriptor["width"] in 1..@max_dimension and
      is_integer(descriptor["height"])
  end
end
