defmodule Jarvis.Host.Presentation do
  @moduledoc """
  Serialized, volatile presentation cache for a trusted host. Pin the actual
  local runtime PID, not a restartable name. Keep only the latest returned
  state. The host owns display clearing, local consent and the poll cadence.
  Never persist the cache or forward it to an unauthorized consumer.
  """
  alias Jarvis.Contract

  @enforce_keys [:server, :project_id, :lease_ms]
  defstruct @enforce_keys ++ [token: nil, view: nil, expires_at_ms: nil]

  @doc "Open an empty cache for an explicitly authorized project. No implicit poll."
  def open(server, project, lease_ms \\ 2_000) do
    if is_pid(server) and node(server) == node() and Process.alive?(server) and
         Contract.id?(project) and is_integer(lease_ms) and lease_ms in 100..10_000 do
      {:ok, %__MODULE__{server: server, project_id: project, lease_ms: lease_ms}}
    else
      {:error, :invalid_presentation}
    end
  end

  @doc "Switch explicitly authorized scopes; discard all previous content before polling."
  def select(%__MODULE__{} = cache, project) do
    if Contract.id?(project),
      do: {:ok, %{reset(cache) | project_id: project}},
      else: {:error, :invalid_presentation, clear(cache)}
  end

  @doc "Local revocation: drop both scope and content. Explicit selection is required again."
  def clear(%__MODULE__{} = cache), do: %{reset(cache) | project_id: nil}

  @doc "Read a fresh cached view and its BEAM monotonic expiry. Clear the display on any error."
  def current(%__MODULE__{} = cache, at \\ now()) do
    cond do
      is_nil(cache.project_id) -> {:clear, :no_scope}
      not Process.alive?(cache.server) -> {:clear, :runtime_unavailable}
      is_nil(cache.view) -> {:clear, :no_frame}
      at >= cache.expires_at_ms -> {:clear, :lease_expired}
      true -> {:ok, cache.view, cache.expires_at_ms}
    end
  end

  @doc "Poll the pinned runtime. A clear outcome always returns an empty cache."
  def poll(%__MODULE__{} = cache) do
    case current(cache) do
      {:clear, reason} when reason in [:no_scope, :runtime_unavailable] ->
        dropped(cache, reason)

      status ->
        cache = if match?({:ok, _, _}, status), do: cache, else: reset(cache)
        deadline = now() + cache.lease_ms

        response =
          safe_call(fn ->
            GenServer.call(
              cache.server,
              {:host_frame, cache.project_id, cache.token},
              min(cache.lease_ms, 5_000)
            )
          end)

        if now() >= deadline or not Process.alive?(cache.server) do
          dropped(cache, :poll_expired)
        else
          admit(cache, response, deadline)
        end
    end
  end

  defp admit(cache, {:ok, %{"disposition" => "clear", "reason" => reason}}, _),
    do: dropped(cache, reason)

  defp admit(
         %{project_id: project} = cache,
         {:ok,
          %{
            "version" => 1,
            "project_id" => project,
            "mode" => "running",
            "storage_ok" => true,
            "disposition" => "replace",
            "token" => token,
            "view" => %{"project_id" => project} = view
          }},
         deadline
       ) do
    if Contract.id?(token) and byte_size(token) == 64 do
      {:ok, :replace, %{cache | token: token, view: view, expires_at_ms: deadline}}
    else
      dropped(cache, :invalid_host_frame)
    end
  end

  defp admit(
         %{project_id: project, token: token} = cache,
         {:ok,
          %{
            "version" => 1,
            "project_id" => project,
            "mode" => "running",
            "storage_ok" => true,
            "disposition" => "unchanged",
            "token" => token,
            "view" => nil
          }},
         deadline
       ) do
    case current(cache) do
      {:ok, _, _} -> {:ok, :unchanged, %{cache | expires_at_ms: deadline}}
      {:clear, reason} -> dropped(cache, reason)
    end
  end

  defp admit(cache, {:error, reason}, _), do: dropped(cache, reason)
  defp admit(cache, _, _), do: dropped(cache, :invalid_host_frame)

  @doc "Prepare a review from the cached displayed step. Never confirm or dispatch it."
  def prepare(%__MODULE__{} = cache, step_id, operation_id \\ :auto) do
    with {:ok, view, _} <- current(cache),
         %{"task_id" => task, "steps" => steps} <- view["task_steps"],
         true <- Enum.any?(steps, &(&1["id"] == step_id and &1["can_prepare_review"])),
         {:ok, preview} <-
           safe_call(fn ->
             Jarvis.prepare_frame_step(
               cache.server,
               cache.project_id,
               cache.token,
               task,
               step_id,
               operation_id
             )
           end) do
      case current(cache) do
        {:ok, _, _} -> {:ok, preview, cache}
        {:clear, reason} -> {:error, reason, reset(cache)}
      end
    else
      {:clear, reason} -> {:error, reason, reset(cache)}
      {:error, reason} -> {:error, reason, reset(cache)}
      _ -> {:error, :task_step_not_reviewable, reset(cache)}
    end
  end

  defp safe_call(fun) do
    fun.()
  catch
    :exit, _ -> {:error, :runtime_unavailable}
  end

  defp dropped(cache, reason), do: {:clear, reason, reset(cache)}
  defp reset(cache), do: %{cache | token: nil, view: nil, expires_at_ms: nil}
  defp now, do: System.monotonic_time(:millisecond)
end
