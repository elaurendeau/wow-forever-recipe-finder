defmodule WowForeverRecipeFinder.RecipeMarketFilter do
  @moduledoc """
  Pure filtering/sorting for a `RecipeMarketResult` list — per
  docs/CODE_STYLE.md § Clean Architecture's Humble Object rule, this
  logic lives here, not inlined in a LiveView `handle_event/3`. See
  docs/PRD.md § 7.14.

  **No separate `source` (vendor/drop/quest) filter, on purpose.**
  An earlier round had one alongside the `acquire_methods` filter
  below, ANDed together — reported back as "nothing shows or hides
  except Pending," because unchecking a Source box silently excluded
  every item of that source regardless of which Method boxes were
  checked (a gold-priced item is also always `source: :vendor`, so
  unchecking Vendor hid it no matter what). The two filters looked
  independent but weren't, in practice, since almost every item's
  source and acquire method are tightly correlated. Method (what you'd
  actually do to get it — pay gold, pay currency, farm it free, or
  it's not captured yet) is the more actionable of the two for this
  page's purpose, so it's now the only acquisition filter; Source
  stays a plain display column.
  """

  alias WowForeverRecipeFinder.{RecipeMarketItem, RecipeMarketResult}

  @known_acquire_methods ~w(gold currency item drop quest pending)
  @known_stock_statuses ~w(limited unlimited unknown)
  @known_factions ~w(alliance horde unknown)

  @type criteria :: %{
          optional(:search) => String.t(),
          optional(:acquire_methods) => MapSet.t(String.t()),
          # `nil` means "no zone restriction" — unlike acquire_methods/
          # stock_statuses/factions, the set of real zone ids isn't a
          # small fixed enum known ahead of time (it depends on
          # whatever the catalog actually has), so there's no
          # `@known_zones` to default this to "everything selected"
          # the same way.
          optional(:zones) => MapSet.t(integer()) | nil,
          optional(:stock_statuses) => MapSet.t(String.t()),
          optional(:factions) => MapSet.t(String.t()),
          optional(:min_sold_per_day) => float() | nil,
          optional(:min_price_copper) => non_neg_integer() | nil,
          optional(:max_cost_copper) => non_neg_integer() | nil,
          optional(:sort_by) =>
            :price | :sold_per_day | :confidence | :cost | :profit | :market_value,
          optional(:sort_dir) => :asc | :desc
        }

  @default_criteria %{
    search: "",
    acquire_methods: MapSet.new(@known_acquire_methods),
    zones: nil,
    stock_statuses: MapSet.new(@known_stock_statuses),
    factions: MapSet.new(@known_factions),
    min_sold_per_day: nil,
    min_price_copper: nil,
    max_cost_copper: nil,
    sort_by: :price,
    sort_dir: :desc
  }

  @spec default_criteria() :: criteria()
  def default_criteria, do: @default_criteria

  @doc "Every acquisition-method category a recipe market item can have, for rendering the filter dropdown."
  @spec known_acquire_methods() :: [String.t()]
  def known_acquire_methods, do: @known_acquire_methods

  @doc "Every stock-status category a recipe market item can have, for rendering the filter dropdown."
  @spec known_stock_statuses() :: [String.t()]
  def known_stock_statuses, do: @known_stock_statuses

  @doc "Every faction category a recipe market item can have, for rendering the filter dropdown."
  @spec known_factions() :: [String.t()]
  def known_factions, do: @known_factions

  @type active_filter ::
          {:search, String.t()}
          | {:acquire_methods, pos_integer(), pos_integer()}
          | {:zones, pos_integer(), pos_integer()}
          | {:stock_statuses, pos_integer(), pos_integer()}
          | {:factions, pos_integer(), pos_integer()}
          | {:min_sold_per_day, float()}
          | {:min_price_copper, non_neg_integer()}
          | {:max_cost_copper, non_neg_integer()}

  @doc """
  Every dimension `criteria` currently narrows below "everything" —
  the data a visitor-facing "you're viewing a filtered subset" banner
  needs, since a narrowed filter is easy to not notice (restored
  silently from the visitor's own browser storage, with only the
  small per-column "(1/6)" counts in the table header as a clue) —
  see docs/PRD.md § 7.14 for the bug report this came from.
  `known_zone_ids` is the current catalog's own zone id list (not a
  compile-time constant, unlike Method/Limited — see this module's own
  moduledoc on `zones`); needed to tell "every zone selected" apart
  from "some subset happens to be the same size."

  Returns `[]` when nothing is narrowed (every dimension at its
  default/"everything selected" state) — the banner simply doesn't
  render then. Each entry carries raw data only, not a label; labeling
  (a human string per entry) is the LiveView's own job, same as every
  other display-formatting concern on this page.
  """
  @spec active_filters(criteria(), [integer()]) :: [active_filter()]
  def active_filters(criteria, known_zone_ids) do
    criteria = Map.merge(@default_criteria, criteria)
    known_zone_count = length(known_zone_ids)

    [
      search_active_filter(criteria.search),
      selection_active_filter(:acquire_methods, criteria.acquire_methods, @known_acquire_methods),
      zones_active_filter(criteria.zones, known_zone_count),
      selection_active_filter(:stock_statuses, criteria.stock_statuses, @known_stock_statuses),
      selection_active_filter(:factions, criteria.factions, @known_factions),
      threshold_active_filter(:min_sold_per_day, criteria.min_sold_per_day),
      threshold_active_filter(:min_price_copper, criteria.min_price_copper),
      threshold_active_filter(:max_cost_copper, criteria.max_cost_copper)
    ]
    |> Enum.reject(&is_nil/1)
  end

  defp search_active_filter(""), do: nil
  defp search_active_filter(search), do: {:search, search}

  defp selection_active_filter(key, selected, known) do
    if MapSet.size(selected) == length(known) do
      nil
    else
      {key, MapSet.size(selected), length(known)}
    end
  end

  # `zones` is only ever `nil` (no restriction) or a concrete set once
  # `ensure_zones_initialized/1` has run — treated the same as "every
  # zone selected" either way, since both mean no restriction.
  defp zones_active_filter(nil, _known_zone_count), do: nil

  defp zones_active_filter(zones, known_zone_count) do
    if MapSet.size(zones) == known_zone_count,
      do: nil,
      else: {:zones, MapSet.size(zones), known_zone_count}
  end

  defp threshold_active_filter(_key, nil), do: nil
  defp threshold_active_filter(key, value), do: {key, value}

  @doc """
  A plain, JSON-safe map for persisting criteria to the visitor's own
  browser storage (see `assets/js/app.js`'s `FilterPersistence` hook)
  — the reverse of `from_storable/1`. `acquire_methods`/
  `stock_statuses` become plain lists (a `MapSet` isn't JSON-safe);
  `zones` becomes a list too, or stays `nil` for "no restriction";
  every other field is already a plain value.
  """
  @spec to_storable(criteria()) :: map()
  def to_storable(criteria) do
    criteria = Map.merge(@default_criteria, criteria)

    %{
      "search" => criteria.search,
      "acquire_methods" => MapSet.to_list(criteria.acquire_methods),
      "zones" => criteria.zones && MapSet.to_list(criteria.zones),
      "stock_statuses" => MapSet.to_list(criteria.stock_statuses),
      "factions" => MapSet.to_list(criteria.factions),
      "min_sold_per_day" => criteria.min_sold_per_day,
      "min_price_copper" => criteria.min_price_copper,
      "max_cost_copper" => criteria.max_cost_copper,
      "sort_by" => to_string(criteria.sort_by),
      "sort_dir" => to_string(criteria.sort_dir)
    }
  end

  @doc """
  The reverse of `to_storable/1` — reads data the visitor's own
  browser handed back, never trusted blindly: an unrecognized
  acquire-method/stock-status value is dropped rather than kept, an
  invalid `sort_by`/`sort_dir` falls back to the default rather than
  raising, and a non-map argument (corrupted/tampered storage) returns
  `default_criteria/0` outright. `zones` isn't validated against a
  known list (there isn't one) — a stale zone id from a since-changed
  catalog just never matches anything, which is harmless.

  A stored `acquire_methods`/`zones`/`stock_statuses` that comes back
  with every box unchecked (an empty list) is treated the same as
  missing/invalid — restored as "every option selected" (or, for
  zones, `nil`/no restriction) rather than literally zero. Clicking
  every checkbox off is a normal in-session Excel-style step (briefly
  showing 0 rows while rebuilding a selection), but it must never be
  the thing that gets permanently persisted: without this, a reload
  after accidentally clearing a dropdown would come back to "0 shown"
  forever, with no visible reason why, since all three dropdowns
  default to "ALL" and there's no legitimate reason to *want* a
  from-scratch page load to start at "show nothing."
  """
  @spec from_storable(term()) :: criteria()
  def from_storable(stored) when is_map(stored) do
    %{
      search: stored["search"] |> to_string(),
      acquire_methods: acquire_methods_from_storable(stored["acquire_methods"]),
      zones: zones_from_storable(stored["zones"]),
      stock_statuses: stock_statuses_from_storable(stored["stock_statuses"]),
      factions: factions_from_storable(stored["factions"]),
      min_sold_per_day: numeric_or_nil(stored["min_sold_per_day"]),
      min_price_copper: numeric_or_nil(stored["min_price_copper"]),
      max_cost_copper: numeric_or_nil(stored["max_cost_copper"]),
      sort_by: sort_by_or_default(stored["sort_by"]),
      sort_dir: sort_dir_or_default(stored["sort_dir"])
    }
  end

  def from_storable(_invalid), do: @default_criteria

  defp acquire_methods_from_storable(methods) when is_list(methods) do
    filtered = methods |> Enum.filter(&(&1 in @known_acquire_methods)) |> MapSet.new()
    if MapSet.size(filtered) == 0, do: MapSet.new(@known_acquire_methods), else: filtered
  end

  defp acquire_methods_from_storable(_invalid), do: MapSet.new(@known_acquire_methods)

  defp zones_from_storable(zones) when is_list(zones) do
    filtered = zones |> Enum.filter(&is_integer/1) |> MapSet.new()
    if MapSet.size(filtered) == 0, do: nil, else: filtered
  end

  defp zones_from_storable(_invalid), do: nil

  defp stock_statuses_from_storable(statuses) when is_list(statuses) do
    filtered = statuses |> Enum.filter(&(&1 in @known_stock_statuses)) |> MapSet.new()
    if MapSet.size(filtered) == 0, do: MapSet.new(@known_stock_statuses), else: filtered
  end

  defp stock_statuses_from_storable(_invalid), do: MapSet.new(@known_stock_statuses)

  defp factions_from_storable(factions) when is_list(factions) do
    filtered = factions |> Enum.filter(&(&1 in @known_factions)) |> MapSet.new()
    if MapSet.size(filtered) == 0, do: MapSet.new(@known_factions), else: filtered
  end

  defp factions_from_storable(_invalid), do: MapSet.new(@known_factions)

  defp numeric_or_nil(value) when is_number(value), do: value
  defp numeric_or_nil(_invalid), do: nil

  defp sort_by_or_default("price"), do: :price
  defp sort_by_or_default("sold_per_day"), do: :sold_per_day
  defp sort_by_or_default("confidence"), do: :confidence
  defp sort_by_or_default("cost"), do: :cost
  defp sort_by_or_default("profit"), do: :profit
  defp sort_by_or_default("market_value"), do: :market_value
  defp sort_by_or_default(_invalid), do: @default_criteria.sort_by

  defp sort_dir_or_default("asc"), do: :asc
  defp sort_dir_or_default("desc"), do: :desc
  defp sort_dir_or_default(_invalid), do: @default_criteria.sort_dir

  @spec apply([RecipeMarketResult.t()], criteria()) :: [RecipeMarketResult.t()]
  def apply(results, criteria) do
    criteria = Map.merge(@default_criteria, criteria)

    results
    |> Enum.filter(&matches?(&1, criteria))
    |> sort(criteria.sort_by, criteria.sort_dir)
  end

  defp matches?(%RecipeMarketResult{} = result, criteria) do
    search_match?(result, criteria.search) and
      acquire_method_match?(result, criteria.acquire_methods) and
      zone_match?(result, criteria.zones) and
      stock_status_match?(result, criteria.stock_statuses) and
      faction_match?(result, criteria.factions) and
      threshold_match?(result.sold_per_day, criteria.min_sold_per_day) and
      threshold_match?(result.price_copper, criteria.min_price_copper) and
      max_threshold_match?(
        RecipeMarketItem.acquire_cost_copper(result.market_item),
        criteria.max_cost_copper
      )
  end

  defp search_match?(_result, ""), do: true

  defp search_match?(%RecipeMarketResult{market_item: item}, search),
    do: String.contains?(String.downcase(item.display_name), String.downcase(search))

  defp acquire_method_match?(%RecipeMarketResult{market_item: item}, acquire_methods),
    do: MapSet.member?(acquire_methods, to_string(RecipeMarketItem.acquire_method(item)))

  # `nil` zones means no restriction. An item with no known location
  # at all always passes too — it isn't the *wrong* zone, its zone is
  # simply unknown, and hiding it would misrepresent that as "not
  # here" (same "unknown bypasses" rule this page already uses
  # elsewhere, e.g. an uncategorized Source).
  defp zone_match?(_result, nil), do: true

  defp zone_match?(%RecipeMarketResult{market_item: item}, zones) do
    case RecipeMarketItem.zone_ids(item) do
      [] -> true
      ids -> Enum.any?(ids, &MapSet.member?(zones, &1))
    end
  end

  defp stock_status_match?(%RecipeMarketResult{market_item: item}, stock_statuses),
    do: MapSet.member?(stock_statuses, to_string(RecipeMarketItem.stock_status(item)))

  # An item can genuinely belong to more than one faction bucket at
  # once (sold by both an Alliance and a separate Horde vendor) — same
  # "matches on any of them" shape as `zone_match?/2`, not a single
  # membership test like `acquire_method_match?/2`/`stock_status_match?/2`.
  defp faction_match?(%RecipeMarketResult{market_item: item}, factions) do
    item
    |> RecipeMarketItem.factions()
    |> Enum.any?(&MapSet.member?(factions, to_string(&1)))
  end

  # A threshold that isn't set never excludes a row. A row missing the
  # underlying value (nil) is excluded once a threshold IS set —
  # showing it would silently misrepresent an unknown value as passing
  # the filter.
  defp threshold_match?(_value, nil), do: true
  defp threshold_match?(nil, _threshold), do: false
  defp threshold_match?(value, threshold), do: value >= threshold

  # The Cost filter is a ceiling ("show me what I can afford"), not a
  # floor like the others above — same semantics as Writs' own
  # "Max cost" filter.
  defp max_threshold_match?(_value, nil), do: true
  defp max_threshold_match?(nil, _threshold), do: false
  defp max_threshold_match?(value, threshold), do: value <= threshold

  # Always sorts the composite key ascending — "descending" is
  # achieved by negating the value inside the key, specifically so
  # the missing-data flag (0 = present, 1 = missing) always sorts the
  # same way regardless of direction: `nil`s sort last whether
  # ascending or descending, never silently in the middle.
  defp sort(results, field, dir) do
    Enum.sort_by(results, &sort_key(&1, field, dir), :asc)
  end

  defp sort_key(result, field, dir) do
    case field_value(result, field) do
      nil -> {1, 0.0}
      value -> {0, signed(value, dir)}
    end
  end

  defp signed(value, :asc), do: value * 1.0
  defp signed(value, :desc), do: value * -1.0

  defp field_value(%RecipeMarketResult{price_copper: v}, :price), do: v
  defp field_value(%RecipeMarketResult{sold_per_day: v}, :sold_per_day), do: v
  defp field_value(%RecipeMarketResult{sale_confidence_pct: v}, :confidence), do: v
  defp field_value(%RecipeMarketResult{profit_copper: v}, :profit), do: v
  defp field_value(%RecipeMarketResult{market_value_copper: v}, :market_value), do: v

  defp field_value(%RecipeMarketResult{market_item: item}, :cost),
    do: RecipeMarketItem.acquire_cost_copper(item)
end
