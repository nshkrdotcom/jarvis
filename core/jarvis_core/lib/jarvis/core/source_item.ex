defmodule Jarvis.Core.SourceItem do
  @moduledoc "Current semantic evidence and explicit source-purpose authorization."
  alias Jarvis.Contracts.EvidenceIdentity
  alias Jarvis.Core.Workstation
  @purposes ~w(capture retain owner_display saved_read index extract interpret answer)

  def representation?(representation), do: Workstation.representation?(representation)

  def rules?(rules, locator) when is_list(rules) do
    Enum.all?(rules, fn
      %{"purpose" => purpose, "locator" => ^locator, "representation" => representation} = rule ->
        map_size(rule) == 3 and purpose in @purposes and representation?(representation)

      _ ->
        false
    end) and Enum.uniq(rules) == rules
  end

  def rules?(_, _), do: false

  def allowed?(%{representation: representation, locator: locator, rules: encoded}, purpose) do
    with {:ok, rules} <- JSON.decode(encoded), true <- rules?(rules, locator) do
      %{"purpose" => purpose, "locator" => locator, "representation" => representation} in rules
    else
      _ -> false
    end
  end

  def allowed?(_, _), do: false

  # Opaque identities are scoped to an enrolled locator, never an executable path.
  def resource_id(locator, key) when is_binary(locator) do
    digest = :crypto.hash(:sha256, :erlang.term_to_binary({locator, key}, [:deterministic]))
    locator <> ":" <> Base.encode16(digest, case: :lower)
  end

  def resource_allowed?(representation, locator, resource)
      when is_binary(locator) and is_binary(resource) do
    representation?(representation) and
      case String.split(resource, ":", parts: 2) do
        [^locator, suffix] -> Regex.match?(~r/\A[0-9a-f]{64}\z/, suffix)
        _ -> false
      end
  end

  def resource_allowed?(_, _, _), do: false

  def valid?(%EvidenceIdentity{schema: 2} = item, %{
        representation: representation,
        locator: locator
      }) do
    item.representation == representation and
      resource_allowed?(representation, locator, item.resource) and
      valid_time?(item) and Workstation.valid?(item, locator)
  end

  def valid?(_, _), do: false

  defp valid_time?(%{occurred_us: nil, time_basis: "unknown", uncertainty_us: nil}), do: true

  defp valid_time?(%{occurred_us: t, time_basis: "source_utc", uncertainty_us: nil}),
    do: is_integer(t) and t < 9_223_372_036_854_775_807

  defp valid_time?(%{occurred_us: t, time_basis: basis, uncertainty_us: u})
       when basis in ~w(source_offset observed_by_host),
       do: is_integer(t) and t < 9_223_372_036_854_775_807 and is_integer(u) and u >= 0

  defp valid_time?(_), do: false
end
