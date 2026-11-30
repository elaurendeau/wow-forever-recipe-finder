defmodule WowForeverRecipeFinder.RecipeMarketFilterTest do
  use ExUnit.Case, async: true

  alias WowForeverRecipeFinder.{
    RecipeMarketFilter,
    RecipeMarketItem,
    RecipeMarketLocation,
    RecipeMarketResult
  }

  defp result(name, source, opts \\ []) do
    %RecipeMarketResult{
      market_item: %RecipeMarketItem{
        wowhead_id: 1,
        display_name: name,
        source: source,
        capture_status: :captured,
        vendor_price_copper: Keyword.get(opts, :vendor_price_copper),
        vendor_currency_cost: Keyword.get(opts, :vendor_currency_cost, []),
        locations: Keyword.get(opts, :locations, [])
      },
      price_copper: Keyword.get(opts, :price),
      sold_per_day: Keyword.get(opts, :spd),
      profit_copper: Keyword.get(opts, :profit),
      market_value_copper: Keyword.get(opts, :market_value)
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

  test "search filters by substring, case-insensitive" do
    results = [result("Recipe: Bolt of Linen", :vendor), result("Recipe: Red Woolen Bag", :drop)]

    filtered = RecipeMarketFilter.apply(results, %{search: "woolen"})

    assert Enum.map(filtered, & &1.market_item.display_name) == ["Recipe: Red Woolen Bag"]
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

  test "sorting by market_value, both directions, nils always last" do
    results = [
      result("High", :vendor, market_value: 1000),
      result("Unknown", :vendor, market_value: nil),
      result("Low", :vendor, market_value: 10)
    ]

    desc = RecipeMarketFilter.apply(results, %{sort_by: :market_value, sort_dir: :desc})
    assert Enum.map(desc, & &1.market_item.display_name) == ["High", "Low", "Unknown"]

    asc = RecipeMarketFilter.apply(results, %{sort_by: :market_value, sort_dir: :asc})
    assert Enum.map(asc, & &1.market_item.display_name) == ["Low", "High", "Unknown"]
  end

  test "zone filter" do
    results = [
      result("Durotar item", :vendor, locations: [location(zone_id: 14)]),
      result("Elwynn item", :vendor, locations: [location(zone_id: 12)])
    ]

    filtered = RecipeMarketFilter.apply(results, %{zones: MapSet.new([14])})

    assert Enum.map(filtered, & &1.market_item.display_name) == ["Durotar item"]
  end

  test "zone filter always shows an item with no known location at all" do
    results = [
      result("Durotar item", :vendor, locations: [location(zone_id: 14)]),
      result("No location known", :vendor, locations: [])
    ]

    filtered = RecipeMarketFilter.apply(results, %{zones: MapSet.new([999])})

    assert Enum.map(filtered, & &1.market_item.display_name) == ["No location known"]
  end

  test "zone filter: nil means no restriction (every item passes)" do
    results = [result("A", :vendor, locations: [location(zone_id: 14)]), result("B", :vendor)]

    filtered = RecipeMarketFilter.apply(results, %{zones: nil})

    assert length(filtered) == 2
  end

  test "an item with a location in more than one zone matches on any of them" do
    results = [
      result("Multi-zone", :vendor, locations: [location(zone_id: 14), location(zone_id: 12)])
    ]

    filtered = RecipeMarketFilter.apply(results, %{zones: MapSet.new([12])})

    assert Enum.map(filtered, & &1.market_item.display_name) == ["Multi-zone"]
  end

  test "stock status filter" do
    results = [
      result("Limited item", :vendor, locations: [location(limited_stock: true)]),
      result("Unlimited item", :vendor, locations: [location(limited_stock: false)]),
      result("Unknown item", :vendor, locations: [])
    ]

    filtered = RecipeMarketFilter.apply(results, %{stock_statuses: MapSet.new(["limited"])})

    assert Enum.map(filtered, & &1.market_item.display_name) == ["Limited item"]
  end

  test "faction filter" do
    results = [
      result("Alliance item", :vendor, locations: [location(friendly_to: [:alliance])]),
      result("Horde item", :vendor, locations: [location(friendly_to: [:horde])]),
      result("Unknown item", :vendor, locations: [])
    ]

    filtered = RecipeMarketFilter.apply(results, %{factions: MapSet.new(["alliance"])})

    assert Enum.map(filtered, & &1.market_item.display_name) == ["Alliance item"]
  end

  test "faction filter: an item sold by both factions matches on either" do
    results = [
      result("Both", :vendor, locations: [location(friendly_to: [:alliance, :horde])]),
      result("Horde only", :vendor, locations: [location(friendly_to: [:horde])])
    ]

    filtered = RecipeMarketFilter.apply(results, %{factions: MapSet.new(["alliance"])})

    assert Enum.map(filtered, & &1.market_item.display_name) == ["Both"]
  end

  test "faction filter: an item with no recorded faction on any location only matches Unknown" do
    results = [
      result("No faction data", :vendor, locations: [location(zone_id: 14)]),
      result("Alliance item", :vendor, locations: [location(friendly_to: [:alliance])])
    ]

    filtered = RecipeMarketFilter.apply(results, %{factions: MapSet.new(["unknown"])})

    assert Enum.map(filtered, & &1.market_item.display_name) == ["No faction data"]
  end

  describe "active_filters/2" do
    test "empty when every dimension is at its default/everything-selected state" do
      criteria = RecipeMarketFilter.default_criteria()

      assert RecipeMarketFilter.active_filters(criteria, [14, 12]) == []
    end

    test "zones at its full concrete set (post-initialization) also counts as not narrowed" do
      criteria = Map.put(RecipeMarketFilter.default_criteria(), :zones, MapSet.new([14, 12]))

      assert RecipeMarketFilter.active_filters(criteria, [14, 12]) == []
    end

    test "reports a non-empty search" do
      criteria = Map.put(RecipeMarketFilter.default_criteria(), :search, "heavy")

      assert RecipeMarketFilter.active_filters(criteria, []) == [{:search, "heavy"}]
    end

    test "reports a narrowed acquire_methods selection, counted against every known method" do
      criteria =
        Map.put(RecipeMarketFilter.default_criteria(), :acquire_methods, MapSet.new(["gold"]))

      assert RecipeMarketFilter.active_filters(criteria, []) == [{:acquire_methods, 1, 6}]
    end

    test "reports a narrowed zones selection, counted against the current catalog's own zones" do
      criteria = Map.put(RecipeMarketFilter.default_criteria(), :zones, MapSet.new([14]))

      assert RecipeMarketFilter.active_filters(criteria, [14, 12, 17]) == [{:zones, 1, 3}]
    end

    test "reports a narrowed stock_statuses selection" do
      criteria =
        Map.put(RecipeMarketFilter.default_criteria(), :stock_statuses, MapSet.new(["limited"]))

      assert RecipeMarketFilter.active_filters(criteria, []) == [{:stock_statuses, 1, 3}]
    end

    test "reports a narrowed factions selection" do
      criteria =
        Map.put(RecipeMarketFilter.default_criteria(), :factions, MapSet.new(["alliance"]))

      assert RecipeMarketFilter.active_filters(criteria, []) == [{:factions, 1, 3}]
    end

    test "reports every active threshold" do
      criteria =
        Map.merge(RecipeMarketFilter.default_criteria(), %{
          min_sold_per_day: 5.0,
          min_price_copper: 100,
          max_cost_copper: 5000
        })

      assert RecipeMarketFilter.active_filters(criteria, []) == [
               {:min_sold_per_day, 5.0},
               {:min_price_copper, 100},
               {:max_cost_copper, 5000}
             ]
    end
  end

  describe "to_storable/1 and from_storable/1" do
    test "round-trips every field" do
      criteria = %{
        search: "Robe",
        acquire_methods: MapSet.new(["gold", "quest"]),
        zones: MapSet.new([14, 17]),
        stock_statuses: MapSet.new(["limited", "unknown"]),
        factions: MapSet.new(["alliance"]),
        min_sold_per_day: 2.5,
        min_price_copper: 100,
        max_cost_copper: 5000,
        sort_by: :cost,
        sort_dir: :asc
      }

      round_tripped =
        criteria
        |> RecipeMarketFilter.to_storable()
        |> RecipeMarketFilter.from_storable()

      assert round_tripped == criteria
    end

    test "zones round-trips as nil (no restriction) too" do
      criteria = Map.put(RecipeMarketFilter.default_criteria(), :zones, nil)

      round_tripped =
        criteria
        |> RecipeMarketFilter.to_storable()
        |> RecipeMarketFilter.from_storable()

      assert round_tripped.zones == nil
    end

    test "from_storable/1 falls back to default_criteria/0 for a non-map (corrupted storage)" do
      assert RecipeMarketFilter.from_storable("garbage") == RecipeMarketFilter.default_criteria()
      assert RecipeMarketFilter.from_storable(nil) == RecipeMarketFilter.default_criteria()
    end

    test "from_storable/1 drops an unrecognized acquire-method value rather than keeping it" do
      stored = %{"acquire_methods" => ["gold", "not_a_real_method"]}

      assert RecipeMarketFilter.from_storable(stored).acquire_methods == MapSet.new(["gold"])
    end

    test "from_storable/1 falls back to every method when acquire_methods itself is missing/invalid" do
      assert RecipeMarketFilter.from_storable(%{}).acquire_methods ==
               MapSet.new(RecipeMarketFilter.known_acquire_methods())

      assert RecipeMarketFilter.from_storable(%{"acquire_methods" => "not_a_list"}).acquire_methods ==
               MapSet.new(RecipeMarketFilter.known_acquire_methods())
    end

    test "from_storable/1 falls back to the default sort rather than raising on an invalid value" do
      stored = %{"sort_by" => "not_a_real_field", "sort_dir" => "sideways"}

      result = RecipeMarketFilter.from_storable(stored)

      assert result.sort_by == RecipeMarketFilter.default_criteria().sort_by
      assert result.sort_dir == RecipeMarketFilter.default_criteria().sort_dir
    end

    test "from_storable/1 drops a non-numeric threshold rather than raising" do
      stored = %{"min_price_copper" => "not_a_number"}

      assert RecipeMarketFilter.from_storable(stored).min_price_copper == nil
    end

    test "from_storable/1 restores an all-unchecked zones list as nil (no restriction), not empty" do
      stored = %{"zones" => []}

      assert RecipeMarketFilter.from_storable(stored).zones == nil
    end

    test "from_storable/1 restores an all-unchecked stock_statuses list as every status, not empty" do
      stored = %{"stock_statuses" => []}

      assert RecipeMarketFilter.from_storable(stored).stock_statuses ==
               MapSet.new(RecipeMarketFilter.known_stock_statuses())
    end

    test "from_storable/1 restores an all-unchecked acquire_methods list as every method, not empty" do
      stored = %{"acquire_methods" => []}

      assert RecipeMarketFilter.from_storable(stored).acquire_methods ==
               MapSet.new(RecipeMarketFilter.known_acquire_methods())
    end

    test "from_storable/1 restores an all-unchecked factions list as every faction, not empty" do
      stored = %{"factions" => []}

      assert RecipeMarketFilter.from_storable(stored).factions ==
               MapSet.new(RecipeMarketFilter.known_factions())
    end
  end
end
