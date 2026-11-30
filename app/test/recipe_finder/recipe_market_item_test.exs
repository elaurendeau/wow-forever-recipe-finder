defmodule WowForeverRecipeFinder.RecipeMarketItemTest do
  use ExUnit.Case, async: true

  alias WowForeverRecipeFinder.RecipeMarketItem

  defp item(opts) do
    %RecipeMarketItem{
      wowhead_id: 1,
      display_name: "Recipe: Test",
      capture_status: Keyword.get(opts, :capture_status, :captured),
      source: Keyword.get(opts, :source),
      vendor_price_copper: Keyword.get(opts, :vendor_price_copper),
      vendor_currency_cost: Keyword.get(opts, :vendor_currency_cost, []),
      vendor_item_cost: Keyword.get(opts, :vendor_item_cost, [])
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
end
