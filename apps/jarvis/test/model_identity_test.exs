defmodule Jarvis.Cognition.ModelIdentityTest do
  use ExUnit.Case, async: true
  alias Jarvis.Cognition.ModelIdentity

  defp reply(body, headers, status \\ "HTTP/1.0 200 OK") do
    status <> "\r\n" <> headers <> "\r\n\r\n" <> body
  end

  defp metadata(info) do
    JSON.encode!(%{"model_info" => info})
  end

  test "Ollama show supports bounded close-delimited and explicit-length replies" do
    body = metadata(%{"qwen3.context_length" => 40_960, "general.name" => "fixture"})
    assert {:ok, 40_960} = ModelIdentity.decode_context_reply(reply(body, "Connection: close"))

    assert {:ok, 40_960} =
             ModelIdentity.decode_context_reply(reply(body, "Content-Length: #{byte_size(body)}"))

    body = metadata(%{"a.context_length" => 98_304, "b.context_length" => 65_536})
    assert {:ok, 65_536} = ModelIdentity.decode_context_reply(reply(body, "Connection: close"))
  end

  test "ambiguous, encoded, truncated and redirected replies fail closed" do
    body = metadata(%{"qwen3.context_length" => 40_960})
    headers = "Content-Length: #{byte_size(body)}"

    for response <- [
          reply(body, headers <> "\r\n" <> headers),
          reply(body, "Content-Length: 1"),
          reply(body, "Content-Length: invalid"),
          reply(body, "Transfer-Encoding: chunked"),
          reply(body, "Content-Encoding: gzip"),
          reply(body, headers, "HTTP/1.0 302 Found")
        ] do
      assert {:error, :context_framing_invalid} = ModelIdentity.decode_context_reply(response)
    end

    assert {:error, :context_json_invalid} =
             ModelIdentity.decode_context_reply(reply("{", "Connection: close"))

    assert {:error, :context_reply_limit} =
             ModelIdentity.decode_context_reply(String.duplicate("x", 2_097_153))
  end

  test "a model ceiling is required, and remote metadata cannot qualify" do
    for info <- [%{}, %{"qwen3.context_length" => 0}, %{"qwen3.context_length" => "40960"}] do
      assert {:error, :context_length_missing} =
               ModelIdentity.decode_context_reply(reply(metadata(info), "Connection: close"))
    end

    remote =
      JSON.encode!(%{
        "model_info" => %{"qwen3.context_length" => 40_960},
        "remote_host" => "fixture"
      })

    assert {:error, :context_remote_model} =
             ModelIdentity.decode_context_reply(reply(remote, "Connection: close"))
  end
end
