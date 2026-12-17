defmodule Jarvis.Cognition.Hindsight do
  @moduledoc "Fixed authenticated loopback projection. SQLite remains the authority."
  @base "http://127.0.0.1:8888"
  @banks "/v1/default/banks"
  @max 262_144
  @schema_limit 1_048_576

  @doc "Full local Hindsight must be qualified with independent PostgreSQL storage."
  def production_identity(
        %{
          image: image,
          openapi: openapi,
          postgres_major: major,
          pgvector_version: vector,
          placement: placement,
          compute: compute
        } = identity
      ) do
    if map_size(identity) == 6 and
         Enum.all?([image, openapi], &(is_binary(&1) and Regex.match?(~r/\A[0-9a-f]{64}\z/, &1))) and
         database_version?(major, vector) and
         placement in [:windows, :wsl] and compute in [:shared, :independent] do
      {:ok, identity}
    else
      {:error, :unqualified_memory}
    end
  end

  def production_identity(_), do: {:error, :unqualified_memory}

  # Deferred integration requirement: verify image/API/model fingerprints, independent DB/extension,
  # local-only providers and async capacity/restore using actual deployed service.
  def qualify_production(_identity, _probe), do: {:error, :unqualified_memory}

  defp database_version?(major, vector) do
    is_integer(major) and major >= 15 and is_binary(vector) and
      Regex.match?(~r/\A[0-9]+\.[0-9]+\.[0-9]+\z/, vector)
  end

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
               @banks,
               "/v1/default/banks/{bank_id}",
               "/v1/default/banks/{bank_id}/stats",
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
         {:ok, 200, %{"banks" => [], "total" => 0, "offset" => 0}} <-
           object(request.(:get, @banks <> "?q=" <> bank, nil)) do
      :deleted
    else
      _ -> :unknown
    end
  end

  defp poll(request, root, bank, op) do
    case object(request.(:get, root <> "/operations/" <> op, nil)) do
      {:ok, 404, _} ->
        :missing

      {:ok, 200, %{"operation_id" => ^op, "status" => status} = row} ->
        if Map.get(row, "bank_id", bank) == bank,
          do: operation_outcome(status, row["child_operations"], op),
          else: :conflict

      {:ok, 200, %{"operation_id" => _}} ->
        :conflict

      {:ok, 409, _} ->
        :conflict

      _ ->
        :unknown
    end
  end

  defp operation_outcome(status, children, _) when children in [nil, []],
    do: poll_outcome(status)

  # Hindsight 1.3.2 creates a parent even for a single submitted item.
  defp operation_outcome(
         status,
         [
           %{
             "operation_id" => child,
             "items_count" => 1,
             "sub_batch_index" => 1,
             "status" => child_status
           }
         ],
         op
       ) do
    case {uuid?(child) and child != op, poll_outcome(status), poll_outcome(child_status)} do
      {true, :completed, :completed} ->
        :completed

      {true, parent, sub}
      when parent in [:pending, :completed] and sub in [:pending, :completed] ->
        :pending

      _ ->
        :conflict
    end
  end

  defp operation_outcome(_, _, _), do: :conflict

  defp verify_document(request, root, job) do
    case object(request.(:get, root <> "/documents/" <> job.document, nil)) do
      {:ok, 200, %{"id" => id, "bank_id" => bank, "original_text" => text} = document}
      when id == job.document and bank == job.generation and text == job.content ->
        if Base.encode16(:crypto.hash(:sha256, text), case: :lower) == job.digest and
             valid_metadata?(document["document_metadata"], job.digest),
           do: consolidation(request, root, bank),
           else: :conflict

      {:ok, 200, _} ->
        :conflict

      _ ->
        :unknown
    end
  end

  defguardp counter(value) when is_integer(value) and value >= 0

  # A completed write can still have outstanding consolidation work.
  defp consolidation(request, root, bank) do
    case object(request.(:get, root <> "/stats", nil)) do
      {:ok, 200,
       %{
         "bank_id" => ^bank,
         "failed_operations" => 0,
         "failed_consolidation" => 0,
         "pending_operations" => ops,
         "pending_consolidation" => pending,
         "total_documents" => count
       }}
      when counter(ops) and counter(pending) and counter(count) and count > 0 ->
        if ops == 0 and pending == 0, do: :verified, else: :pending

      {:ok, 200, _} ->
        :conflict

      _ ->
        :unknown
    end
  end

  defp valid_metadata?(nil, _), do: true
  defp valid_metadata?(%{"digest" => digest, "manifest_version" => "1"}, digest), do: true
  defp valid_metadata?(_, _), do: false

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
      {:ok, 200, %{"results" => rows} = response} when is_list(rows) and length(rows) <= 64 ->
        facts = response["source_facts"]
        groups = Enum.map(rows, &documents(&1, facts))
        partial = response["source_facts_truncated"] == true or nil in groups
        {:ok, Enum.reject(groups, &is_nil/1), if(partial, do: :partial, else: :available)}

      _ ->
        {:error, :unattributed}
    end
  end

  defp documents(%{"source_fact_ids" => ids}, facts)
       when is_list(ids) and length(ids) in 1..16 and is_map(facts) do
    docs =
      Enum.map(ids, fn id ->
        case Map.get(facts, id) do
          %{"id" => ^id} = fact when is_binary(id) and id != "" -> direct_document(fact)
          _ -> nil
        end
      end)

    unless nil in docs, do: Enum.uniq(docs)
  end

  defp documents(row, _) do
    if doc = direct_document(row), do: [doc]
  end

  defp direct_document(%{"document_id" => doc} = row) do
    if row["type"] != "observation" and row["source_fact_ids"] in [nil, []] and
         identifier?(doc, "d-"),
       do: doc
  end

  defp direct_document(_), do: nil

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
    # The pinned schema is larger than a normal result. Keep evidence bounded separately.
    limit = if path == "/openapi.json", do: @schema_limit, else: @max

    opts = [
      method: method,
      url: @base <> path,
      headers: [{"authorization", "Bearer " <> key}],
      redirect: false,
      retry: false,
      decode_body: false,
      receive_timeout: 2_000,
      connect_options: [timeout: 500],
      into: &bounded(&1, &2, limit)
    ]

    opts = if is_nil(body), do: opts, else: Keyword.put(opts, :json, body)

    case Req.request(opts) do
      {:ok, %{status: code, body: bytes}} when is_binary(bytes) and byte_size(bytes) <= limit ->
        {:ok, code, bytes}

      _ ->
        {:error, :unavailable}
    end
  end

  defp bounded({:data, chunk}, {request, response}, limit) do
    bytes = if is_binary(response.body), do: response.body, else: <<>>

    if byte_size(bytes) + byte_size(chunk) <= limit do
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
        case poll(request, root, bank, op) do
          :completed -> verify_document(request, root, job)
          :missing -> :unknown
          outcome -> outcome
        end

      {:ok, 409, _} ->
        :conflict

      _ ->
        :unknown
    end
  end

  defp poll_outcome(status) do
    case status do
      "not_found" -> :missing
      "completed" -> :completed
      s when s in ["pending", "processing"] -> :pending
      _ -> :conflict
    end
  end
end
