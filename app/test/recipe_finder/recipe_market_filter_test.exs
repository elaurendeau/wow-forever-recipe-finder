defmodule WowForeverRecipeFinder.RecipeMarketFilterTest do
  use ExUnit.Case, async: true

  alias WowForeverRecipeFinder.{RecipeMarketFilter, RecipeMarketItem, RecipeMarketResult}

  defp result(name, source, opts \\ []) do
    %RecipeMarketResult{
      market_item: %RecipeMarketItem{
        wowhead_id: 1,
        display_name: name,
        source: source,
        capture_status: :captured
      },
      price_copper: Keyword.get(opts, :price),
      sold_per_day: Keyword.get(opts, :spd)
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
end
