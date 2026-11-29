defmodule WowForeverRecipeFinder.RecipeMarketMapPlacementTest do
  @moduledoc """
  Pure placement/grouping tests against a small, real-shaped
  `WorldMap` (no gateway, no I/O) — per docs/ELIXIR_TEST_MANIFESTO.md
  § What Still Gets a Plain Unit Test.
  """
  use ExUnit.Case, async: true

  alias WowForeverRecipeFinder.{
    RecipeMarketItem,
    RecipeMarketLocation,
    RecipeMarketMapPlacement,
    RecipeMarketResult,
    WorldMap
  }

  @world_map %WorldMap{
    continents: [],
    towns: [],
    zones: [
      %{
        area: 14,
        name: "Durotar",
        continent: "kalimdor",
        label: {20_806, 16_340},
        rect: {{18_268, 14_648}, {23_344, 18_032}},
        polygons: []
      }
    ]
  }

  defp location(opts) do
    %RecipeMarketLocation{
      npc_id: Keyword.get(opts, :npc_id),
      npc_name: Keyword.get(opts, :npc_name, "Grimtak"),
      zone_id: Keyword.get(opts, :zone_id, 14),
      way_x: Keyword.get(opts, :way_x, 50.0),
      way_y: Keyword.get(opts, :way_y, 50.0),
      friendly_to: Keyword.get(opts, :friendly_to, [:horde]),
      role: []
    }
  end

  defp result(name, locations) do
    %RecipeMarketResult{
      market_item: %RecipeMarketItem{
        wowhead_id: 1,
        display_name: name,
        source: :vendor,
        capture_status: :captured,
        locations: locations
      }
    }
  end

  describe "location_pins/2" do
    test "places a location with coordinates and a known zone on the canvas" do
      r = result("Recipe: A", [location(npc_id: 1)])

      [pin] = RecipeMarketMapPlacement.location_pins([r], @world_map)

      assert pin.npc_name == "Grimtak"
      assert pin.x == 18_268 + (23_344 - 18_268) * 0.5
      assert pin.y == 14_648 + (18_032 - 14_648) * 0.5
    end

    test "never places a location with no zone_id" do
      r = result("Recipe: A", [location(npc_id: 1, zone_id: nil)])

      assert RecipeMarketMapPlacement.location_pins([r], @world_map) == []
    end

    test "never places a location with no coordinates" do
      r = result("Recipe: A", [location(npc_id: 1, way_x: nil)])

      assert RecipeMarketMapPlacement.location_pins([r], @world_map) == []
    end

    test "never places a location whose zone isn't on the map" do
      r = result("Recipe: A", [location(npc_id: 1, zone_id: 999_999)])

      assert RecipeMarketMapPlacement.location_pins([r], @world_map) == []
    end

    test "two items sold by the same NPC share one pin, not two" do
      shared_npc = location(npc_id: 1, npc_name: "Grimtak")

      results = [
        result("Recipe: A", [shared_npc]),
        result("Recipe: B", [shared_npc])
      ]

      pins = RecipeMarketMapPlacement.location_pins(results, @world_map)

      assert length(pins) == 1
      assert [%{entries: entries}] = pins
      assert length(entries) == 2

      assert Enum.map(entries, & &1.result.market_item.display_name) == [
               "Recipe: A",
               "Recipe: B"
             ]
    end

    test "an NPC with no id falls back to a zone+coordinate pin key" do
      r1 = result("Recipe: A", [location(npc_id: nil, npc_name: "Mystery Vendor")])
      r2 = result("Recipe: B", [location(npc_id: nil, npc_name: "Mystery Vendor")])

      pins = RecipeMarketMapPlacement.location_pins([r1, r2], @world_map)

      assert length(pins) == 1
    end

    test "one item with two locations gets two separate pins" do
      r =
        result("Recipe: A", [
          location(npc_id: 1, npc_name: "Grimtak"),
          location(npc_id: 2, npc_name: "Naluk", way_x: 60.0)
        ])

      pins = RecipeMarketMapPlacement.location_pins([r], @world_map)

      assert length(pins) == 2
      assert Enum.map(pins, & &1.npc_name) |> Enum.sort() == ["Grimtak", "Naluk"]
    end
  end

  describe "zone_name/2" do
    test "the zone's own display name, from the world map" do
      assert RecipeMarketMapPlacement.zone_name(14, @world_map) == "Durotar"
    end

    test "nil for a zone id the map has no entry for, never a fabricated name" do
      assert RecipeMarketMapPlacement.zone_name(999_999, @world_map) == nil
    end

    test "nil for a nil zone id" do
      assert RecipeMarketMapPlacement.zone_name(nil, @world_map) == nil
    end
  end
end
