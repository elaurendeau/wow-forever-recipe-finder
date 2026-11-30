defmodule WowForeverRecipeFinder.RecipeMarketItemTest do
  use ExUnit.Case, async: true

  alias WowForeverRecipeFinder.{RecipeMarketItem, RecipeMarketLocation}

  defp item(opts) do
    %RecipeMarketItem{
      wowhead_id: 1,
      display_name: "Recipe: Test",
      capture_status: Keyword.get(opts, :capture_status, :captured),
      source: Keyword.get(opts, :source),
      vendor_price_copper: Keyword.get(opts, :vendor_price_copper),
      vendor_currency_cost: Keyword.get(opts, :vendor_currency_cost, []),
      vendor_item_cost: Keyword.get(opts, :vendor_item_cost, []),
      locations: Keyword.get(opts, :locations, [])
    }
  end

  defp location(opts) do
    %RecipeMarketLocation{
      friendly_to: Keyword.get(opts, :friendly_to, []),
      role: [],
      zone_id: Keyword.get(opts, :zone_id),
      limited_stock: Keyword.get(opts, :limited_stock)
    }
  end

  describe "acquire_method/1" do
    test "a known gold price wins, even over a recorded currency/item cost" do
      assert RecipeMarketItem.acquire_method(
               item(
                 vendor_price_copper: 1000,
                 vendor_currency_cost: [%{currency_id: 3402, amount: 10}],
                 vendor_item_cost: [%{item_id: 5, amount: 1}]
               )
             ) == :gold
    end

    test "a currency cost, when there's no gold price" do
      assert RecipeMarketItem.acquire_method(
               item(vendor_currency_cost: [%{currency_id: 3402, amount: 10}])
             ) == :currency
    end

    test "an item cost, when there's no gold price or currency cost" do
      assert RecipeMarketItem.acquire_method(item(vendor_item_cost: [%{item_id: 5, amount: 1}])) ==
               :item
    end

    test "drop and quest are kept as separate buckets, not merged into one 'free'" do
      assert RecipeMarketItem.acquire_method(item(source: :drop)) == :drop
      assert RecipeMarketItem.acquire_method(item(source: :quest)) == :quest
    end

    test "pending — a single coarse bucket — for everything else" do
      assert RecipeMarketItem.acquire_method(item(source: :vendor)) == :pending

      assert RecipeMarketItem.acquire_method(item(capture_status: :no_seller_on_wowhead)) ==
               :pending

      assert RecipeMarketItem.acquire_method(item(capture_status: :skipped_drop)) == :pending
    end
  end

  describe "acquire_cost_copper/1" do
    test "the gold price itself, for a :gold item" do
      assert RecipeMarketItem.acquire_cost_copper(item(vendor_price_copper: 1000)) == 1000
    end

    test "0, for a confirmed-free drop or quest item — a real fact, not a fabricated guess" do
      assert RecipeMarketItem.acquire_cost_copper(item(source: :drop)) == 0
    end

    test "nil for a currency-only cost — no gold-equivalent value is known" do
      assert RecipeMarketItem.acquire_cost_copper(
               item(vendor_currency_cost: [%{currency_id: 3402, amount: 10}])
             ) == nil
    end

    test "nil for an item-only cost — no gold-equivalent value is known" do
      assert RecipeMarketItem.acquire_cost_copper(
               item(vendor_item_cost: [%{item_id: 5, amount: 1}])
             ) == nil
    end

    test "nil for a pending item" do
      assert RecipeMarketItem.acquire_cost_copper(item(source: :vendor)) == nil
    end
  end

  describe "zone_ids/1" do
    test "every distinct zone id across every location, deduplicated" do
      item =
        item(
          locations: [
            location(zone_id: 14),
            location(zone_id: 17),
            location(zone_id: 14)
          ]
        )

      assert Enum.sort(RecipeMarketItem.zone_ids(item)) == [14, 17]
    end

    test "a location with no zone id is excluded, not a nil entry" do
      item = item(locations: [location(zone_id: nil), location(zone_id: 14)])

      assert RecipeMarketItem.zone_ids(item) == [14]
    end

    test "[] for an item with no locations at all" do
      assert RecipeMarketItem.zone_ids(item(locations: [])) == []
    end
  end

  describe "stock_status/1" do
    test ":limited when any location is known limited, even if another isn't" do
      item =
        item(locations: [location(limited_stock: false), location(limited_stock: true)])

      assert RecipeMarketItem.stock_status(item) == :limited
    end

    test ":unlimited only once every location with a recorded value says so" do
      item = item(locations: [location(limited_stock: false), location(limited_stock: false)])

      assert RecipeMarketItem.stock_status(item) == :unlimited
    end

    test ":unknown when no location has a recorded value either way" do
      assert RecipeMarketItem.stock_status(item(locations: [location(limited_stock: nil)])) ==
               :unknown

      assert RecipeMarketItem.stock_status(item(locations: [])) == :unknown
    end
  end

  describe "factions/1" do
    test "every distinct faction across every location" do
      item =
        item(
          locations: [
            location(friendly_to: [:alliance]),
            location(friendly_to: [:horde])
          ]
        )

      assert RecipeMarketItem.factions(item) == [:alliance, :horde]
    end

    test "a single location friendly to both factions at once (a neutral NPC)" do
      item = item(locations: [location(friendly_to: [:alliance, :horde])])

      assert RecipeMarketItem.factions(item) == [:alliance, :horde]
    end

    test "[:unknown] when no location has a recorded faction at all" do
      assert RecipeMarketItem.factions(item(locations: [location(friendly_to: [])])) == [:unknown]
      assert RecipeMarketItem.factions(item(locations: [])) == [:unknown]
    end
  end
end
