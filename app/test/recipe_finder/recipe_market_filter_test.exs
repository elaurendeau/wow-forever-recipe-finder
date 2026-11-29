defmodule WowForeverRecipeFinder.RecipeMarketFilterTest do
  use ExUnit.Case, async: true

  alias WowForeverRecipeFinder.{RecipeMarketFilter, RecipeMarketItem, RecipeMarketResult}

  defp result(name, source, opts \\ []) do
    %RecipeMarketResult{
      market_item: %RecipeMarketItem{
        wowhead_id: 1,
        display_name: name,
        source: source,
        capture_status: :captured,
        vendor_price_copper: Keyword.get(opts, :vendor_price_copper),
        vendor_currency_cost: Keyword.get(opts, :vendor_currency_cost, [])
      },
      price_copper: Keyword.get(opts, :price),
      sold_per_day: Keyword.get(opts, :spd),
      profit_copper: Keyword.get(opts, :profit)
    }
  end

  test "search filters by substring, case-insensitive" do
    results = [result("Recipe: Bolt of Linen", :vendor), result("Recipe: Red Woolen Bag", :drop)]

    filtered = RecipeMarketFilter.apply(results, %{search: "woolen"})

    assert Enum.map(filtered, & &1.market_item.display_name) == ["Recipe: Red Woolen Bag"]
  end

  test "source filter" do
    results = [result("A", :vendor), result("B", :drop), result("C", :quest)]

    filtered = RecipeMarketFilter.apply(results, %{sources: MapSet.new(["drop"])})

    assert Enum.map(filtered, & &1.market_item.display_name) == ["B"]
  end

  test "source filter always shows an item with no recorded source category" do
    results = [result("A", :vendor), result("Uncategorized", nil)]

    filtered = RecipeMarketFilter.apply(results, %{sources: MapSet.new(["drop"])})

    assert Enum.map(filtered, & &1.market_item.display_name) == ["Uncategorized"]
  end

  test "threshold filters: a row missing the underlying value is excluded once a threshold is set" do
    results = [
      result("Has data", :vendor, price: 500),
      result("Missing data", :vendor, price: nil)
    ]

    filtered = RecipeMarketFilter.apply(results, %{min_price_copper: 1})

    assert Enum.map(filtered, & &1.market_item.display_name) == ["Has data"]
  end

  test "defaults to sorting by price descending, nils always last" do
    results = [
      result("Cheap", :vendor, price: 10),
      result("Unknown", :vendor, price: nil),
      result("Expensive", :vendor, price: 1000)
    ]

    sorted = RecipeMarketFilter.apply(results, %{})

    assert Enum.map(sorted, & &1.market_item.display_name) == ["Expensive", "Cheap", "Unknown"]
  end

  test "sorting by sold/day, both directions, nils always last" do
    results = [
      result("Fast", :vendor, spd: 50.0),
      result("Unknown", :vendor, spd: nil),
      result("Slow", :vendor, spd: 1.0)
    ]

    desc = RecipeMarketFilter.apply(results, %{sort_by: :sold_per_day, sort_dir: :desc})
    assert Enum.map(desc, & &1.market_item.display_name) == ["Fast", "Slow", "Unknown"]

    asc = RecipeMarketFilter.apply(results, %{sort_by: :sold_per_day, sort_dir: :asc})
    assert Enum.map(asc, & &1.market_item.display_name) == ["Slow", "Fast", "Unknown"]
  end

  test "acquire method filter" do
    results = [
      result("Gold", :vendor, vendor_price_copper: 1000),
      result("Currency", :vendor, vendor_currency_cost: [%{currency_id: 3402, amount: 10}]),
      result("Free", :drop)
    ]

    filtered = RecipeMarketFilter.apply(results, %{acquire_methods: MapSet.new(["gold"])})

    assert Enum.map(filtered, & &1.market_item.display_name) == ["Gold"]
  end

  test "cost filter is a ceiling, not a floor — a row missing a gold cost is excluded once it's set" do
    results = [
      result("Cheap", :vendor, vendor_price_copper: 100),
      result("Expensive", :vendor, vendor_price_copper: 10_000),
      result("Currency-only", :vendor, vendor_currency_cost: [%{currency_id: 3402, amount: 10}])
    ]

    filtered = RecipeMarketFilter.apply(results, %{max_cost_copper: 500})

    assert Enum.map(filtered, & &1.market_item.display_name) == ["Cheap"]
  end

  test "sorting by cost, both directions, nils (no known gold cost) always last" do
    results = [
      result("Pricey", :vendor, vendor_price_copper: 1000),
      result("Currency-only", :vendor, vendor_currency_cost: [%{currency_id: 3402, amount: 10}]),
      result("Cheap", :vendor, vendor_price_copper: 10)
    ]

    desc = RecipeMarketFilter.apply(results, %{sort_by: :cost, sort_dir: :desc})
    assert Enum.map(desc, & &1.market_item.display_name) == ["Pricey", "Cheap", "Currency-only"]

    asc = RecipeMarketFilter.apply(results, %{sort_by: :cost, sort_dir: :asc})
    assert Enum.map(asc, & &1.market_item.display_name) == ["Cheap", "Pricey", "Currency-only"]
  end

  test "sorting by profit, both directions, nils always last" do
    results = [
      result("Profitable", :vendor, profit: 500),
      result("Unknown", :vendor, profit: nil),
      result("Losing", :vendor, profit: -200)
    ]

    desc = RecipeMarketFilter.apply(results, %{sort_by: :profit, sort_dir: :desc})
    assert Enum.map(desc, & &1.market_item.display_name) == ["Profitable", "Losing", "Unknown"]

    asc = RecipeMarketFilter.apply(results, %{sort_by: :profit, sort_dir: :asc})
    assert Enum.map(asc, & &1.market_item.display_name) == ["Losing", "Profitable", "Unknown"]
  end
end
