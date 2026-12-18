defmodule Jarvis.Contracts.ProfileLimits do
  @moduledoc "Finite profile-wide journal limits, independent of payload holding policies."
  @mib 1_048_576
  @bounds %{
    "metadata_bytes" => (16 * @mib)..(65_536 * @mib),
    "maintenance_reserve_bytes" => (16 * @mib)..(4096 * @mib)
  }

  def bounds, do: @bounds

  def defaults do
    %{
      "metadata_bytes" => 1024 * @mib,
      "maintenance_reserve_bytes" => 256 * @mib
    }
  end

  def valid?(settings) when is_map(settings) and map_size(settings) == map_size(@bounds) do
    Enum.all?(@bounds, fn {field, range} -> settings[field] in range end)
  end

  def valid?(_), do: false
end
