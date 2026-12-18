defmodule Jarvis.Cognition.ModelIdentity do
  @moduledoc "Bounded, fixed loopback Ollama identity and context metadata."
  @base "http://127.0.0.1:11434"
  @limit 65_536
  @context_reply_limit 2_097_152

  def current?(%{mode: :test}), do: true

  def current?(%{
        mode: :local,
        destination: @base,
        model_digest: digest,
        client: %{model: model, adapter: Inference.Adapters.Ollixir}
      })
      when is_binary(digest) and is_binary(model) do
    with true <- Regex.match?(~r/\A[0-9a-f]{64}\z/, digest),
         {:ok, %{"models" => models}} when is_list(models) <-
           request(:get, "/api/tags", nil, @limit, 1_500),
         [%{"digest" => ^digest}] <- Enum.filter(models, &(is_map(&1) and &1["name"] == model)) do
      true
    else
      _ -> false
    end
  rescue
    _ -> false
  end

  def current?(_), do: false

  @doc "Read the exact local model's advertised context ceiling; no default guess."
  def context_limit(%{
        mode: :local,
        destination: @base,
        client: %{model: model, adapter: Inference.Adapters.Ollixir}
      })
      when is_binary(model) do
    result =
      with {:ok, metadata} <-
             request(
               :post,
               "/api/show",
               %{model: model, verbose: false},
               @context_reply_limit,
               5_000
             ) do
        metadata_limit(metadata)
      end

    report_context_limit(result)
  rescue
    _ -> report_context_limit({:error, :context_exception})
  end

  def context_limit(_), do: {:error, :context_unavailable}

  # Req/Finch own framing and transport. Disable redirects, retries, automatic
  # decompression/decoding and credential forwarding. Only a complete bounded
  # success response may qualify metadata; truncated/oversized bodies do not.
  defp request(method, path, json, limit, timeout) do
    deadline = System.monotonic_time(:millisecond) + timeout

    opts = [
      method: method,
      url: @base <> path,
      redirect: false,
      retry: false,
      raw: true,
      compressed: false,
      connect_options: [timeout: 500],
      pool_timeout: 500,
      receive_timeout: timeout,
      into: fn {:data, chunk}, {req, resp} ->
        bytes = if is_binary(resp.body), do: resp.body, else: <<>>

        if resp.status == 200 and byte_size(bytes) + byte_size(chunk) <= limit and
             System.monotonic_time(:millisecond) < deadline do
          {:cont, {req, %{resp | body: bytes <> chunk}}}
        else
          {:halt, {req, %{resp | body: :rejected}}}
        end
      end
    ]

    opts = if is_nil(json), do: opts, else: Keyword.put(opts, :json, json)

    with {:ok, %Req.Response{status: 200, body: bytes} = response} when is_binary(bytes) <-
           Req.request(opts),
         true <- byte_size(bytes) <= limit and System.monotonic_time(:millisecond) < deadline,
         true <- Req.Response.get_header(response, "content-encoding") in [[], ["identity"]],
         {:ok, decoded} when is_map(decoded) <- JSON.decode(bytes) do
      {:ok, decoded}
    else
      _ -> {:error, :metadata_unavailable}
    end
  end

  defp report_context_limit({:ok, limit} = result) do
    Jarvis.Diagnostics.emit(:activity_lab, %{
      component: :cognition,
      stage: :context_metadata,
      status: :accepted,
      count: limit
    })

    result
  end

  defp report_context_limit({:error, reason}) do
    Jarvis.Diagnostics.emit(:activity_lab, %{
      component: :cognition,
      stage: :context_metadata,
      status: :failed,
      reason: reason
    })

    {:error, :context_unavailable}
  end

  @doc "Validate decoded Ollama model metadata independently of the transport."
  def metadata_limit(%{"model_info" => info} = decoded) when is_map(info) do
    if Enum.all?([decoded["remote_host"], decoded["remote_model"]], &(&1 in [nil, ""])) do
      lengths =
        for {key, n} <- info,
            is_binary(key) and String.ends_with?(key, ".context_length") and is_integer(n) and
              n > 0,
            do: n

      case lengths do
        [] -> {:error, :context_length_missing}
        _ -> {:ok, min(65_536, Enum.min(lengths))}
      end
    else
      {:error, :context_remote_model}
    end
  end

  def metadata_limit(_), do: {:error, :context_length_missing}
end
