defmodule Jarvis.Cognition.ModelIdentity do
  @moduledoc "Bounded, fixed loopback Ollama identity check; never follows redirects."
  @limit 65_536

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
      }) do
    body = JSON.encode!(%{model: model})

    case :gen_tcp.connect({127, 0, 0, 1}, 11_434, [:binary, active: false, packet: :raw], 500) do
      {:ok, socket} ->
        try do
          read_context_limit(socket, body)
        after
          :gen_tcp.close(socket)
        end

      _ ->
        {:error, :context_unavailable}
    end
  rescue
    _ -> {:error, :context_unavailable}
  end

  def context_limit(_), do: {:error, :context_unavailable}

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
    request = [
      "POST /api/show HTTP/1.1\r\nHost: 127.0.0.1:11434\r\nConnection: close\r\nContent-Type: application/json\r\nContent-Length: ",
      Integer.to_string(byte_size(body)),
      "\r\n\r\n",
      body
    ]

    with :ok <- :gen_tcp.send(socket, request),
         {:ok, reply} <-
           receive_bytes(socket, <<>>, System.monotonic_time(:millisecond) + 2000, 2_097_152),
         [header, data] <- :binary.split(reply, "\r\n\r\n"),
         true <-
           String.starts_with?(header, "HTTP/1.1 200 ") or
             String.starts_with?(header, "HTTP/1.0 200 "),
         true <- length_matches?(header, data),
         {:ok, %{"model_info" => info}} when is_map(info) <- JSON.decode(data),
         lengths when lengths != [] <- context_lengths(info) do
      {:ok, min(65_536, Enum.min(lengths))}
    else
      _ -> {:error, :context_unavailable}
    end
  end

  defp context_lengths(info) do
    for {key, n} <- info,
        String.ends_with?(key, ".context_length") and is_integer(n) and n > 0,
        do: n
  end
end
