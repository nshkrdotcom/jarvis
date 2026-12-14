defmodule Jarvis.Cognition.ModelIdentity do
  @moduledoc "Bounded, fixed loopback Ollama identity check; never follows redirects."
  @limit 65_536
  @context_reply_limit 2_097_152

  def current?(%{mode: :test}), do: true

  def current?(%{
        mode: :local,
        destination: "http://127.0.0.1:11434",
        model_digest: digest,
        client: %{model: model, adapter: Inference.Adapters.Ollixir}
      })
      when is_binary(digest) do
    with true <- Regex.match?(~r/\A[0-9a-f]{64}\z/, digest),
         {:ok, socket} <-
           :gen_tcp.connect({127, 0, 0, 1}, 11_434, [:binary, active: false, packet: :raw], 500) do
      try do
        with :ok <-
               :gen_tcp.send(
                 socket,
                 "GET /api/tags HTTP/1.1\r\nHost: 127.0.0.1:11434\r\nConnection: close\r\n\r\n"
               ),
             {:ok, reply} <-
               receive_bytes(socket, <<>>, System.monotonic_time(:millisecond) + 1500),
             [header, body] <- :binary.split(reply, "\r\n\r\n"),
             true <-
               String.starts_with?(header, "HTTP/1.1 200 ") or
                 String.starts_with?(header, "HTTP/1.0 200 "),
             true <- length_matches?(header, body),
             {:ok, %{"models" => models}} <- JSON.decode(body),
             [%{"digest" => ^digest}] <- Enum.filter(models, &(&1["name"] == model)) do
          true
        else
          _ -> false
        end
      after
        :gen_tcp.close(socket)
      end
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
        destination: "http://127.0.0.1:11434",
        client: %{model: model, adapter: Inference.Adapters.Ollixir}
      })
      when is_binary(model) do
    body = JSON.encode!(%{model: model, verbose: false})
    report_context_limit(fetch_context_limit(body))
  rescue
    _ -> report_context_limit({:error, :context_exception})
  end

  def context_limit(_), do: {:error, :context_unavailable}

  defp fetch_context_limit(body) do
    case :gen_tcp.connect({127, 0, 0, 1}, 11_434, [:binary, active: false, packet: :raw], 500) do
      {:ok, socket} ->
        try do
          read_context_limit(socket, body)
        after
          :gen_tcp.close(socket)
        end

      _ ->
        {:error, :context_connect_failed}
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

  defp receive_bytes(socket, acc, deadline, limit \\ @limit) do
    if byte_size(acc) > limit do
      {:error, :limit}
    else
      case :gen_tcp.recv(socket, 0, max(0, deadline - System.monotonic_time(:millisecond))) do
        {:ok, chunk} -> receive_bytes(socket, acc <> chunk, deadline, limit)
        {:error, :closed} -> {:ok, acc}
        error -> error
      end
    end
  end

  defp length_matches?(header, body) do
    case Regex.scan(~r/^content-length: ([0-9]{1,8})\r?$/im, header) do
      [[_, n]] ->
        String.to_integer(n) == byte_size(body) and
          not Regex.match?(~r/^transfer-encoding:/im, header)

      _ ->
        false
    end
  end

  defp read_context_limit(socket, body) do
    # HTTP/1.0 deliberately requests EOF framing. Ollama's larger /api/show
    # replies may have no Content-Length. Read only to a bounded, clean EOF.
    # Never follow redirects, accept compressed/chunked bytes as JSON, or guess.
    request = [
      "POST /api/show HTTP/1.0\r\nHost: 127.0.0.1:11434\r\nConnection: close\r\nContent-Type: application/json\r\nContent-Length: ",
      Integer.to_string(byte_size(body)),
      "\r\n\r\n",
      body
    ]

    with :ok <- :gen_tcp.send(socket, request),
         {:ok, reply} <-
           receive_bytes(
             socket,
             <<>>,
             System.monotonic_time(:millisecond) + 5000,
             @context_reply_limit
           ) do
      decode_context_reply(reply)
    else
      {:error, :limit} -> {:error, :context_reply_limit}
      {:error, :timeout} -> {:error, :context_reply_timeout}
      _ -> {:error, :context_transport_failed}
    end
  end

  @doc false
  def decode_context_reply(reply)
      when is_binary(reply) and byte_size(reply) <= @context_reply_limit do
    with [header, data] <- :binary.split(reply, "\r\n\r\n"),
         :ok <- context_framing(header, data),
         {:ok, decoded} <- decode_metadata(data) do
      metadata_limit(decoded)
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :context_framing_invalid}
    end
  end

  def decode_context_reply(_), do: {:error, :context_reply_limit}

  defp context_framing(header, data) do
    if success_status?(header) and
         not Regex.match?(~r/^transfer-encoding:|^content-encoding:/im, header) and
         eof_length_matches?(header, data),
       do: :ok,
       else: {:error, :context_framing_invalid}
  end

  defp success_status?(header),
    do: String.starts_with?(header, ["HTTP/1.1 200 ", "HTTP/1.0 200 "])

  defp eof_length_matches?(header, data) do
    case Regex.scan(~r/^content-length:[^\r\n]*/im, header) do
      [] -> true
      [_] -> length_matches?(header, data)
      _ -> false
    end
  end

  defp decode_metadata(data) do
    case JSON.decode(data) do
      {:ok, decoded} when is_map(decoded) -> {:ok, decoded}
      _ -> {:error, :context_json_invalid}
    end
  end

  defp metadata_limit(%{"model_info" => info} = decoded) when is_map(info) do
    if Enum.all?([decoded["remote_host"], decoded["remote_model"]], &(&1 in [nil, ""])) do
      advertised_limit(info)
    else
      {:error, :context_remote_model}
    end
  end

  defp metadata_limit(_), do: {:error, :context_length_missing}

  defp advertised_limit(info) do
    case context_lengths(info) do
      [] -> {:error, :context_length_missing}
      lengths -> {:ok, min(65_536, Enum.min(lengths))}
    end
  end

  defp context_lengths(info) do
    for {key, n} <- info,
        String.ends_with?(key, ".context_length") and is_integer(n) and n > 0,
        do: n
  end
end
