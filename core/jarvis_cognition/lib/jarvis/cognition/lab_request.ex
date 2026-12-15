defmodule Jarvis.Cognition.LabRequest do
  @moduledoc false
  alias Jarvis.Diagnostics

  @overhead 4096
  @output 1024
  @allocation_step 4096
  @minimum_allocation 8192
  @receive_timeout 50_000

  def context_size(packet_bytes, schema_bytes, ceiling)
      when is_integer(packet_bytes) and packet_bytes >= 0 and is_integer(schema_bytes) and
             schema_bytes >= 0 and is_integer(ceiling) and ceiling > 0 do
    required = packet_bytes + schema_bytes + @overhead + @output

    if required <= ceiling do
      rounded = div(required + @allocation_step - 1, @allocation_step) * @allocation_step
      {:ok, min(ceiling, max(@minimum_allocation, rounded))}
    else
      {:error, :context_exceeded}
    end
  end

  def context_size(_, _, _), do: {:error, :context_unavailable}

  def context_budget(input, schema, ceiling) when is_binary(input) do
    packet_bytes = byte_size(input)
    schema_bytes = byte_size(JSON.encode!(schema))
    result = context_size(packet_bytes, schema_bytes, ceiling)

    fields = %{
      component: :cognition,
      stage: :context_budget,
      bytes: packet_bytes,
      schema_bytes: schema_bytes,
      context_ceiling: ceiling,
      required_tokens: packet_bytes + schema_bytes + @overhead + @output
    }

    Diagnostics.emit(:activity_lab, Map.merge(fields, budget_fields(result)))
    result
  end

  defp budget_fields({:ok, size}), do: %{status: :accepted, context_tokens: size}
  defp budget_fields({:error, reason}), do: %{status: :failed, reason: reason}

  # The route has already been validated. These fixed transport options are
  # internal, never supplied by a route owner. Do not retry an uncertain call.
  def complete(client, messages, opts) do
    started = System.monotonic_time(:millisecond)

    Diagnostics.emit(:activity_lab, %{
      component: :cognition,
      stage: :provider_start,
      status: :issued,
      context_tokens: get_in(opts, [:options, :num_ctx]),
      timeout_ms: @receive_timeout
    })

    result = call_provider(local_client(client), messages, opts)

    fields = %{
      component: :cognition,
      stage: :provider_result,
      duration_ms: System.monotonic_time(:millisecond) - started
    }

    Diagnostics.emit(:activity_lab, Map.merge(fields, provider_fields(result)))
    result
  end

  defp local_client(%{adapter: Inference.Adapters.Ollixir} = client) do
    transport = [retry: false, redirect: false, receive_timeout: @receive_timeout, api_key: nil]
    %{client | adapter_opts: Keyword.put(client.adapter_opts, :client_opts, transport)}
  end

  defp call_provider(client, messages, opts) do
    Inference.complete(client, messages, opts)
  rescue
    error ->
      Diagnostics.exception(:activity_lab, error, __STACKTRACE__, %{
        component: :cognition,
        stage: :provider_exception,
        status: :failed
      })

      {:error, :provider_exception}
  catch
    kind, _ ->
      Diagnostics.emit(:activity_lab, %{
        component: :cognition,
        stage: :provider_exception,
        status: :failed,
        reason: kind
      })

      {:error, :provider_exception}
  end

  # Never forward provider messages, response bodies or arbitrary metadata.
  # Only scalar classification and the nested error's module/code are useful.
  def provider_fields({:ok, %Inference.Response{} = response}) do
    usage = response.usage || %{}

    %{
      status: :ok,
      bytes: if(is_binary(response.text), do: byte_size(response.text)),
      prompt_tokens: token_count(usage, :prompt_tokens),
      completion_tokens: token_count(usage, :completion_tokens),
      finish: finish_code(response.finish_reason)
    }
  end

  def provider_fields({:ok, _}), do: %{status: :ok}

  def provider_fields({:error, %{category: category, reason: reason, metadata: metadata}})
      when is_map(metadata) do
    provider = Map.get(metadata, :provider_error)

    %{
      status: :failed,
      kind: atom_code(category),
      reason: atom_code(reason),
      http_status: http_status(metadata),
      exception: error_class(provider),
      check: provider_code(provider)
    }
  end

  def provider_fields({:error, reason}), do: %{status: :failed, reason: atom_code(reason)}
  def provider_fields(_), do: %{status: :unexpected_result}

  defp http_status(metadata) do
    case Map.get(metadata, :provider_http_status) do
      status when is_integer(status) and status in 100..599 -> status
      _ -> nil
    end
  end

  defp error_class(%{__struct__: module}) when is_atom(module), do: module
  defp error_class(_), do: nil

  defp provider_code(%{reason: reason}), do: atom_code(reason)
  defp provider_code(%{type: type}), do: atom_code(type)
  defp provider_code(_), do: nil

  defp token_count(usage, key) when is_map(usage) do
    case Map.get(usage, key) do
      count when is_integer(count) and count >= 0 -> count
      _ -> nil
    end
  end

  defp token_count(_, _), do: nil

  defp finish_code("stop"), do: :stop
  defp finish_code("length"), do: :length
  defp finish_code(_), do: :unclassified

  defp atom_code(value) when is_atom(value), do: value
  defp atom_code(_), do: :unclassified
end
