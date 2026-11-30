defmodule WowForeverRecipeFinder.RecipeMarketMapPlacement do
  @moduledoc """
  Places every `RecipeMarketResult`'s known locations on the `WorldMap`
  canvas and groups them into one pin per NPC/spot — see docs/PRD.md §
  7.14. Fetching the map goes through the configured `WorldMapGateway`
  (Dependency Inversion, per docs/CODE_STYLE.md § SOLID); placement/
  grouping itself is pure, no I/O.

  Unlike `WritMapPlacement` (one hand-in per writ), a single recipe
  market item can have several locations (multiple sellers, or
  separate Alliance/Horde quest versions), and several different items
  can share the very same NPC — a vendor who sells three different
  recipes gets one pin covering all three, not three overlapping pins.

  A location whose zone isn't on the map, or that has no coordinates
  at all (confirmed real gaps — dungeon and Darkmoon Faire NPCs, per
  docs/DATA_SOURCES.md), has no canvas position and is simply never
  placed — it's still a real location, just shown as text only,
  never hidden.
  """

  alias WowForeverRecipeFinder.{
    RecipeMarketItem,
    RecipeMarketLocation,
    RecipeMarketResult,
    WorldMap
  }

  @type entry :: %{result: RecipeMarketResult.t(), location: RecipeMarketLocation.t()}

  @type pin :: %{
          id: String.t(),
          npc_name: String.t() | nil,
          zone_id: integer() | nil,
          x: float(),
          y: float(),
          way_x: float() | nil,
          way_y: float() | nil,
          friendly_to: [RecipeMarketLocation.faction()],
          entries: [entry()]
        }

  @doc "Loads the vector world map via the configured gateway."
  @spec load_world_map() ::
          {:ok, WorldMap.t()} | {:error, WowForeverRecipeFinder.WorldMapLoadError.t()}
  def load_world_map, do: world_map_gateway().load()

  @doc """
  One pin per distinct NPC/spot across every result and every one of
  its locations — an NPC selling several different recipe items gets
  one pin listing all of them, not one pin per item.
  """
  @spec location_pins([RecipeMarketResult.t()], WorldMap.t()) :: [pin()]
  def location_pins(results, %WorldMap{} = world_map) do
    for result <- results,
        location <- result.market_item.locations,
        point = canvas_point(location, world_map),
        point != nil do
      {pin_id(location), location, point, %{result: result, location: location}}
    end
    |> Enum.group_by(fn {id, _location, _point, _entry} -> id end)
    |> Enum.map(&to_pin/1)
    |> Enum.sort_by(&(&1.npc_name || ""))
  end

  @doc """
  Every pin id a given item (by `wowhead_id`) appears on — a plain
  list, not a single id like `WritMapPlacement.pin_id_by_writ_id/1`,
  since one recipe market item can have several locations (and so
  several pins), unlike a writ's single hand-in. Used to flash every
  one of an item's pins at once when its table row is hovered/checked
  (see assets/js/app.js's `WritRowHover` hook, generalized to accept a
  space-separated list of ids for this reuse).
  """
  @spec pin_ids_by_wowhead_id([pin()]) :: %{optional(pos_integer()) => [String.t()]}
  def pin_ids_by_wowhead_id(pins) do
    for pin <- pins,
        entry <- pin.entries,
        reduce: %{} do
      acc ->
        wowhead_id = entry.result.market_item.wowhead_id
        Map.update(acc, wowhead_id, [pin.id], &[pin.id | &1])
    end
  end

  @doc ~S|The TomTom-style waypoint for a pin, e.g. "/way Dustwallow Marsh 40.8 28" — `nil` when the pin's zone isn't on this map (shouldn't happen for a placed pin, but never a fabricated command).|
  @spec waypoint_command(pin(), WorldMap.t()) :: String.t() | nil
  def waypoint_command(pin, world_map) do
    case zone_name(pin.zone_id, world_map) do
      nil -> nil
      zone -> "/way #{zone} #{format_coord(pin.way_x)} #{format_coord(pin.way_y)}"
    end
  end

  defp format_coord(value) when is_float(value) and value == trunc(value),
    do: Integer.to_string(trunc(value))

  defp format_coord(value), do: :erlang.float_to_binary(value * 1.0, [:compact, decimals: 1])

  @doc "A zone's own display name, from the world map's own zone list — `nil` for a zone id the map has no entry for."
  @spec zone_name(integer() | nil, WorldMap.t()) :: String.t() | nil
  def zone_name(nil, _world_map), do: nil

  def zone_name(zone_id, %WorldMap{zones: zones}) do
    case Enum.find(zones, &(&1.area == zone_id)) do
      %{name: name} -> name
      nil -> nil
    end
  end

  @doc """
  Every distinct zone a given result set's items have a known location
  in, as `{zone_id, label}` pairs sorted by label — for the Zone
  filter dropdown's own option list (there's no static, compile-time
  "every zone" constant the way there is for Method, since this
  depends entirely on what's actually in the catalog). A zone id the
  world map has no name for still gets a pair (labeled `"Zone #id"`,
  never silently dropped) — it's a real, distinct, filterable zone
  even without a friendly name for it.
  """
  @spec known_zones([RecipeMarketResult.t()], WorldMap.t()) :: [{integer(), String.t()}]
  def known_zones(results, %WorldMap{} = world_map) do
    results
    |> Enum.flat_map(&RecipeMarketItem.zone_ids(&1.market_item))
    |> Enum.uniq()
    |> Enum.map(&{&1, zone_name(&1, world_map) || "Zone ##{&1}"})
    |> Enum.sort_by(fn {_id, label} -> label end)
  end

  defp to_pin({id, grouped}) do
    {_id, location, point, _entry} = List.first(grouped)
    {x, y} = point

    %{
      id: id,
      npc_name: location.npc_name,
      zone_id: location.zone_id,
      x: x,
      y: y,
      way_x: location.way_x,
      way_y: location.way_y,
      friendly_to: location.friendly_to,
      entries: Enum.map(grouped, fn {_id, _location, _point, entry} -> entry end)
    }
  end

  defp canvas_point(%{zone_id: nil}, _world_map), do: nil
  defp canvas_point(%{way_x: nil}, _world_map), do: nil
  defp canvas_point(%{way_y: nil}, _world_map), do: nil

  defp canvas_point(location, %WorldMap{zones: zones}) do
    case Enum.find(zones, &(&1.area == location.zone_id)) do
      %{rect: {{x1, y1}, {x2, y2}}} ->
        {x1 + (x2 - x1) * location.way_x / 100, y1 + (y2 - y1) * location.way_y / 100}

      _no_rect_or_unknown_zone ->
        nil
    end
  end

  defp pin_id(%{npc_id: npc_id}) when is_integer(npc_id), do: "npc-#{npc_id}"
  defp pin_id(%{zone_id: zone_id, way_x: x, way_y: y}), do: "spot-#{zone_id}-#{x}-#{y}"

  defp world_map_gateway do
    Application.get_env(
      :recipe_finder,
      :world_map_gateway,
      WowForeverRecipeFinder.Gateways.PrivFileWorldMapGateway
    )
  end
end
