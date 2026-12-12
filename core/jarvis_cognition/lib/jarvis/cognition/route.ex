defmodule Jarvis.Cognition.Route do
  @moduledoc "Host-configured, explicitly qualified completion route. Locality is not an isolation proof."
  alias Jarvis.Contract
  @enforce_keys [:id, :mode, :client, :destination, :account]
  defstruct @enforce_keys ++ [qualified?: false, structured?: false, model_digest: nil]
  @type t :: %__MODULE__{}

  def validate(%__MODULE__{client: %Inference.Client{} = client} = route) do
    basic =
      valid_route_fields?(route) and is_binary(client.model) and
        client.model != "" and client.defaults == [] and Keyword.keyword?(client.adapter_opts)

    if basic and allowed?(route, client), do: :ok, else: {:error, :unqualified_route}
  end

  def validate(_), do: {:error, :unqualified_route}

  defp allowed?(%{mode: :local, destination: destination}, client) do
    client.adapter in [Inference.Adapters.Ollixir, Inference.Adapters.LlamaCpp] and
      Enum.all?(Keyword.keys(client.adapter_opts), &(&1 in [:base_url, :api_key])) and
      Enum.uniq(Keyword.keys(client.adapter_opts)) == Keyword.keys(client.adapter_opts) and
      Keyword.get(client.adapter_opts, :base_url) == destination and
      match?(
        %URI{scheme: scheme, host: host, userinfo: nil, query: nil, fragment: nil}
        when scheme in ["http", "https"] and host in ["127.0.0.1", "::1"],
        URI.parse(destination)
      )
  end

  defp allowed?(%{mode: :cloud}, %{adapter: Inference.Adapters.ASM, provider: :codex} = client) do
    :agent_session in client.admitted_kinds and
      not Enum.any?(
        [:session, :session_opts, :asm_module, :stream_opts],
        &Keyword.has_key?(client.adapter_opts, &1)
      ) and
      safe_query_opts?(Keyword.get(client.adapter_opts, :query_opts, []))
  end

  defp allowed?(%{mode: :test}, %{adapter: Inference.Adapters.Mock}), do: true
  defp allowed?(_, _), do: false

  # Host must qualify a dedicated completion-only execution context. No arbitrary
  # user-provided options are accepted. Restrict the per-route native settings.
  defp safe_query_opts?(opts) do
    Keyword.keyword?(opts) and
      not Enum.any?(
        [
          :tools,
          :tool_choice,
          :host_tools,
          :dynamic_tools,
          :allowed_tools,
          :session_id,
          :session,
          :prompt,
          :completion_only
        ],
        &Keyword.has_key?(opts, &1)
      )
  end

  def public(route) do
    %{
      "id" => route.id,
      "mode" => Atom.to_string(route.mode),
      "destination" => route.destination,
      "account" => route.account,
      "model" => route.client.model,
      "structured" => route.structured?,
      "model_digest" => route.model_digest
    }
  end

  defp valid_route_fields?(route) do
    Contract.id?(route.id) and Contract.id?(route.account) and
      Contract.text?(route.destination, 256) and route.qualified? == true and
      is_boolean(route.structured?)
  end
end
