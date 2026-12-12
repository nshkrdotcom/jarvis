defmodule Jarvis.Core.TimelineCursor do
  @moduledoc "Actor-bound immutable query pagination. No untrusted term decoding."
  @lifetime 120_000

  def issue(secret, binding, {cut, time, id}, now) do
    bytes = JSON.encode!([1, binding, cut, time, id, now + @lifetime])
    Base.url_encode64(:crypto.mac(:hmac, :sha256, secret, bytes) <> bytes, padding: false)
  end

  def verify(secret, binding, token, now) when is_binary(token) and byte_size(token) <= 2048 do
    with {:ok, <<mac::binary-size(32), bytes::binary>>} <-
           Base.url_decode64(token, padding: false),
         true <- :crypto.hash_equals(mac, :crypto.mac(:hmac, :sha256, secret, bytes)),
         {:ok, [1, ^binding, cut, time, id, deadline]} <- JSON.decode(bytes),
         true <-
           is_integer(cut) and cut >= 0 and is_integer(time) and is_binary(id) and
             byte_size(id) <= 64,
         true <- is_integer(deadline) and now < deadline and deadline <= now + @lifetime do
      {:ok, {cut, time, id}}
    else
      _ -> {:error, :invalid_cursor}
    end
  end

  def verify(_, _, _, _), do: {:error, :invalid_cursor}
end
