defmodule Jarvis.Cognition.Hindsight do
  @moduledoc "Fixed authenticated loopback projection. SQLite remains the authority."
  @base "http://127.0.0.1:8888"
  @banks "/v1/default/banks"
  @max 262_144

  def execute(key, config, job) do
    with true <- byte_size(key) in 32..256 and Regex.match?(~r/\A[A-Za-z0-9_.-]+\z/, key),
         request = fn method, path, body ->
           authorized_request(config, key, method, path, body)
         end,
         :ok <- probe(request, config.openapi) do
      case job do
        %{action: :recall, generation: generation, question: question} ->
          recall(request, generation, question)

        _ ->
          perform(request, job)
      end
    else
      _ -> :unavailable
    end
  rescue
    _ -> :unavailable
  catch
    _, _ -> :unavailable
  end

  def probe(request, digest) do
    with {:ok, 200, bytes} <- request.(:get, "/openapi.json", nil),
         true <- Base.encode16(:crypto.hash(:sha256, bytes), case: :lower) == digest,
         {:ok, %{"info" => %{"version" => "1.3.2"}, "paths" => paths}} <- JSON.decode(bytes),
         true <-
           Enum.all?(
             [
               "/v1/default/banks/{bank_id}",
               "/v1/default/banks/{bank_id}/memories",
               "/v1/default/banks/{bank_id}/operations/{operation_id}",
               "/v1/default/banks/{bank_id}/documents/{document_id}",
               "/v1/default/banks/{bank_id}/memories/recall"
             ],
             &Map.has_key?(paths, &1)
           ) do
      :ok
    else
      _ -> {:error, :contract_mismatch}
    end
  end

  def perform(request, %{action: :retain, generation: bank, document: doc, operation: op} = job) do
    root = bank_path(bank)

    with true <- identifier?(doc, "d-") and uuid?(op),
         {:ok, status, _} when status in [200, 201] <-
           request.(:put, root, %{"name" => bank, "config" => %{}}) do
      case poll(request, root, bank, op) do
        :completed ->
          verify_document(request, root, job)

        :missing ->
          body = %{
            "items" => [
              %{
                "content" => job.content,
                "document_id" => doc,
                "timestamp" => "unset",
                "metadata" => %{"manifest_version" => "1", "digest" => job.digest}
              }
            ],
            "async" => true,
            "operation_id" => op
          }

          publish_memory(request, root, body, bank, op, job)

        :conflict ->
          :conflict

        other ->
          other
      end
    else
      _ -> :unavailable
    end
  end

  def perform(request, %{action: :retire, generation: bank}) do
    root = bank_path(bank)

    with {:ok, status, _} when status in [200, 204, 404] <- request.(:delete, root, nil),
         {:ok, 200, list} when is_list(list) <- object(request.(:get, @banks, nil)),
         true <- Enum.all?(list, &match?(%{"bank_id" => id} when is_binary(id), &1)),
         false <- Enum.any?(list, &(&1["bank_id"] == bank)) do
      :deleted
    else
      _ -> :unknown
    end
  end

  defp poll(request, root, bank, op) do
    case object(request.(:get, root <> "/operations/" <> op, nil)) do
      {:ok, 404, _} ->
        :missing

      {:ok, 200, %{"operation_id" => ^op, "bank_id" => ^bank, "status" => status} = row} ->
        if Map.get(row, "child_operations", []) == [] do
          poll_outcome(status)
        else
          :conflict
        end

      {:ok, 409, _} ->
        :conflict

      _ ->
        :unknown
    end
  end

  defp verify_document(request, root, job) do
    case object(request.(:get, root <> "/documents/" <> job.document, nil)) do
      {:ok, 200, %{"id" => id, "bank_id" => bank, "original_text" => text}}
      when id == job.document and bank == job.generation and text == job.content ->
        if Base.encode16(:crypto.hash(:sha256, text), case: :lower) == job.digest,
          do: :verified,
          else: :conflict

      {:ok, 200, _} ->
        :conflict

      _ ->
        :unknown
    end
  end

  # Return candidate document identities only; any incomplete attribution
  # means this result supplies no evidence. Local generation/cut checks follow.
  def recall(request, generation, query) when is_binary(query) and byte_size(query) in 1..1024 do
    body = %{
      "query" => query,
      "max_tokens" => 800,
      "include" => %{
        "entities" => nil,
        "chunks" => %{"max_tokens" => 512},
        "source_facts" => %{"max_tokens" => 512}
      }
    }

    case object(request.(:post, bank_path(generation) <> "/memories/recall", body)) do
      {:ok, 200, %{"results" => rows}} when is_list(rows) and length(rows) <= 64 ->
        {:ok,
         Enum.flat_map(rows, fn
           %{"document_id" => doc, "source_facts" => []} ->
             if identifier?(doc, "d-"), do: [[doc]], else: []

           %{"source_facts" => facts} when is_list(facts) and length(facts) in 1..16 ->
             docs = Enum.map(facts, & &1["document_id"])
             if Enum.all?(docs, &identifier?(&1, "d-")), do: [Enum.uniq(docs)], else: []

           _ ->
             []
         end)}

      _ ->
        {:error, :unattributed}
    end
  end

  defp object({:ok, code, bytes}) when is_binary(bytes) do
    case JSON.decode(bytes) do
      {:ok, value} -> {:ok, code, value}
      _ -> {:ok, code, nil}
    end
  end

  defp object(other), do: other

  defp bank_path(bank) do
    true = identifier?(bank, "g-")
    @banks <> "/" <> bank
  end

  defp identifier?(value, prefix),
    do:
      is_binary(value) and byte_size(value) == 34 and String.starts_with?(value, prefix) and
        Regex.match?(~r/\A[0-9a-f]{32}\z/, binary_part(value, 2, 32))

  defp uuid?(value),
    do:
      is_binary(value) and
        Regex.match?(
          ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/,
          value
        )

  defp request(key, method, path, body) do
    # No redirects, retries, arbitrary origins or unbounded decoded bodies.
    opts = [
      method: method,
      url: @base <> path,
      headers: [{"authorization", "Bearer " <> key}],
      redirect: false,
      retry: false,
      decode_body: false,
      receive_timeout: 2_000,
      connect_options: [timeout: 500],
      into: &bounded/2
    ]

    opts = if is_nil(body), do: opts, else: Keyword.put(opts, :json, body)

    case Req.request(opts) do
      {:ok, %{status: code, body: bytes}} when is_binary(bytes) and byte_size(bytes) <= @max ->
        {:ok, code, bytes}

      _ ->
        {:error, :unavailable}
    end
  end

  defp bounded({:data, chunk}, {request, response}) do
    bytes = if is_binary(response.body), do: response.body, else: <<>>

    if byte_size(bytes) + byte_size(chunk) <= @max do
      {:cont, {request, %{response | body: bytes <> chunk}}}
    else
      {:halt, {request, %{response | body: :limit}}}
    end
  end

  defp authorized_request(config, key, method, path, body) do
    if config.permit.(), do: request(key, method, path, body), else: {:error, :denied}
  end

  defp publish_memory(request, root, body, bank, op, job) do
    case object(request.(:post, root <> "/memories", body)) do
      {:ok, code,
       %{"success" => true, "bank_id" => ^bank, "items_count" => 1, "operation_id" => ^op}}
      when code in [200, 202] ->
        if poll(request, root, bank, op) == :completed,
          do: verify_document(request, root, job),
          else: :pending

      {:ok, 409, _} ->
        :conflict

      _ ->
        :unknown
    end
  end

  defp poll_outcome(status) do
    case status do
      "completed" -> :completed
      s when s in ["pending", "processing"] -> :pending
      _ -> :conflict
    end
  end
end
