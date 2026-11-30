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

  @type criteria :: %{
          optional(:search) => String.t(),
          optional(:acquire_methods) => MapSet.t(String.t()),
          optional(:min_sold_per_day) => float() | nil,
          optional(:min_price_copper) => non_neg_integer() | nil,
          optional(:max_cost_copper) => non_neg_integer() | nil,
          optional(:sort_by) => :price | :sold_per_day | :confidence | :cost | :profit,
          optional(:sort_dir) => :asc | :desc
        }

  @default_criteria %{
    search: "",
    acquire_methods: MapSet.new(@known_acquire_methods),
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

  defp field_value(%RecipeMarketResult{market_item: item}, :cost),
    do: RecipeMarketItem.acquire_cost_copper(item)
end
