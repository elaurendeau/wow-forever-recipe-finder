defmodule WowForeverRecipeFinder.RecipeMarketTest do
  use ExUnit.Case, async: true

  alias WowForeverRecipeFinder.{
    Item,
    ItemPrice,
    Pattern,
    PriceSnapshot,
    RecipeMarket,
    RecipeMarketItem
  }

  defp market_item(opts) do
    %RecipeMarketItem{
      wowhead_id: Keyword.fetch!(opts, :wowhead_id),
      display_name: Keyword.get(opts, :display_name, "Recipe: Test"),
      source: Keyword.get(opts, :source, :vendor),
      vendor_price_copper: Keyword.get(opts, :vendor_price_copper),
      vendor_currency_cost: Keyword.get(opts, :vendor_currency_cost, []),
      capture_status: Keyword.get(opts, :capture_status, :captured)
    }
  end

  defp snapshot(prices) do
    %PriceSnapshot{
      prices_by_item_id:
        Map.new(prices, fn {id, region_avg, recent} ->
          {id,
           %ItemPrice{
             wowhead_id: id,
             price_copper: region_avg,
             sold_per_day: 5.0,
             sale_confidence_pct: 80.0,
             recent_value_copper: recent
           }}
        end)
    }
  end

  defp pattern(name) do
    %Pattern{
      profession_slug: "tailoring",
      crafted_item: %Item{wowhead_id: 999, display_name: name, wiki_slug: name},
      name: name,
      tier: :apprentice,
      skill: 1,
      source: :vendor,
      wiki_slug: name,
      resolution_status: :resolved,
      reagents: []
    }
  end

  describe "compute_result/4" do
    test "joins the item's own AH price under the chosen basis" do
      item = market_item(wowhead_id: 1)
      snap = snapshot([{1, 500, 600}])

      assert RecipeMarket.compute_result(item, snap, :region_avg, %{}).price_copper == 500
      assert RecipeMarket.compute_result(item, snap, :recent, %{}).price_copper == 600
    end

    test "nil price, never a fabricated zero, when the item isn't in the snapshot" do
      item = market_item(wowhead_id: 1)
      snap = snapshot([])

      result = RecipeMarket.compute_result(item, snap, :recent, %{})

      assert result.price_copper == nil
      assert result.sold_per_day == nil
      assert result.sale_confidence_pct == nil
      assert result.market_value_copper == nil
    end

    test "market_value_copper is always TSM's own Market Value, regardless of the chosen price_basis" do
      item = market_item(wowhead_id: 1)

      snap = %PriceSnapshot{
        prices_by_item_id: %{
          1 => %ItemPrice{
            wowhead_id: 1,
            price_copper: 500,
            sold_per_day: 5.0,
            sale_confidence_pct: 80.0,
            recent_value_copper: 600,
            market_value_copper: 550
          }
        }
      }

      assert RecipeMarket.compute_result(item, snap, :region_avg, %{}).market_value_copper == 550
      assert RecipeMarket.compute_result(item, snap, :recent, %{}).market_value_copper == 550
    end

    test "attaches every pattern that teaches it, from the pre-built lookup" do
      item = market_item(wowhead_id: 1)
      snap = snapshot([])
      p = pattern("Scorpid Surprise")

      result = RecipeMarket.compute_result(item, snap, :recent, %{1 => [p]})

      assert Enum.map(result.patterns, & &1.name) == ["Scorpid Surprise"]
    end

    test "no patterns, an empty list, never a crash, when nothing in the lookup matches" do
      item = market_item(wowhead_id: 1)
      snap = snapshot([])

      result = RecipeMarket.compute_result(item, snap, :recent, %{2 => [pattern("Other")]})

      assert result.patterns == []
    end

    test "profit is (price after the 5% AH cut) minus the gold acquire cost" do
      item = market_item(wowhead_id: 1, vendor_price_copper: 1000)
      snap = snapshot([{1, nil, 1900}])

      result = RecipeMarket.compute_result(item, snap, :recent, %{})

      # round(1900 * 0.95) - 1000 = 1805 - 1000 = 805
      assert result.profit_copper == 805
    end

    test "profit for a free (drop/quest) item is the full post-cut sale price" do
      item = market_item(wowhead_id: 1, source: :drop, vendor_price_copper: nil)
      snap = snapshot([{1, nil, 1900}])

      result = RecipeMarket.compute_result(item, snap, :recent, %{})

      assert result.profit_copper == 1805
    end

    test "nil profit, never a fabricated number, when only a currency cost is known" do
      item =
        market_item(
          wowhead_id: 1,
          vendor_price_copper: nil,
          vendor_currency_cost: [%{currency_id: 3402, amount: 35}]
        )

      snap = snapshot([{1, nil, 1900}])

      result = RecipeMarket.compute_result(item, snap, :recent, %{})

      assert result.profit_copper == nil
    end

    test "nil profit when the AH price itself is unknown, regardless of acquire cost" do
      item = market_item(wowhead_id: 1, vendor_price_copper: 1000)
      snap = snapshot([])

      result = RecipeMarket.compute_result(item, snap, :recent, %{})

      assert result.profit_copper == nil
    end
  end

  describe "tsm_group_import_string/2" do
    defp result_for(wowhead_id) do
      %WowForeverRecipeFinder.RecipeMarketResult{market_item: market_item(wowhead_id: wowhead_id)}
    end

    test "lists every result's own recipe item id, deduplicated, under the given group name" do
      results = [result_for(1), result_for(2), result_for(1)]

      assert RecipeMarket.tsm_group_import_string(results, "My Flips") ==
               "group:My Flips,i:1,i:2"
    end

    test "defaults to \"Recipe Market Flip\" when no group name is given" do
      assert RecipeMarket.tsm_group_import_string([result_for(1)]) ==
               "group:Recipe Market Flip,i:1"
    end
  end
end
