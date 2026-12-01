defmodule WowForeverRecipeFinder.RecipeMarket do
  @moduledoc """
  The use case behind docs/PRD.md § 7.14: browse every recipe/pattern
  item this app has real acquisition data for, see its current AH
  price (same visitor-chosen price basis as every other page), and
  which pattern(s)/profession(s) it teaches. See
  `WowForeverRecipeFinder.RecipeMarketItem`'s own doc for what
  "real acquisition data" does and doesn't cover.

  Reuses `PriceSnapshot.fetch_price/2` for the AH-side join (same as
  every other page) and the main catalog gateway for the
  teaches-what-pattern join — this context's only job is combining
  the two, not duplicating either.

  `market_value_copper` is always TSM's own "Market Value" figure
  (see `ItemPrice`'s own doc) regardless of which `price_basis` the
  visitor has chosen for `price_copper` — a steadier reference figure
  to sanity-check a possibly-sporadic Sell price against, not another
  basis choice.
  """

  alias WowForeverRecipeFinder.{
    PriceSnapshot,
    ProfitComputation,
    RecipeMarketItem,
    RecipeMarketResult,
    TsmGroupExport
  }

  # The standard WoW/Classic cut taken on a successful auction sale —
  # same rate and same point of application (only on the sell side)
  # as `ProfitComputation`'s own `@ah_cut_pct`; duplicated rather than
  # shared since the two modules' profit shapes differ enough (this
  # one has no per-unit "crafts" multiplier) that a shared helper
  # would need its own indirection for no real gain.
  @ah_cut_pct 0.05

  @doc """
  Every recipe market item, joined against `snapshot` for its own
  current AH price/sold-per-day/confidence under `price_basis`, and
  against the main catalog for which pattern(s) it teaches. One result
  per item regardless of whether it has real acquisition data —
  filtering happens in `RecipeMarketFilter`, not here.
  """
  @spec compute_results(PriceSnapshot.t(), ProfitComputation.price_basis()) :: [
          RecipeMarketResult.t()
        ]
  def compute_results(%PriceSnapshot{} = snapshot, price_basis) do
    patterns_by_wowhead_id = patterns_by_recipe_cost_item_id()

    recipe_market_gateway().list_items()
    |> Enum.map(&compute_result(&1, snapshot, price_basis, patterns_by_wowhead_id))
  end

  @doc """
  The pure join for one market item — no gateway call, no I/O.
  `patterns_by_wowhead_id` is the same lookup `compute_results/2`
  builds once up front (a plain map, not a gateway call), so this
  stays independently unit-testable.
  """
  @spec compute_result(
          WowForeverRecipeFinder.RecipeMarketItem.t(),
          PriceSnapshot.t(),
          ProfitComputation.price_basis(),
          %{optional(pos_integer()) => [WowForeverRecipeFinder.Pattern.t()]}
        ) :: RecipeMarketResult.t()
  def compute_result(market_item, snapshot, price_basis, patterns_by_wowhead_id) do
    {price, sold_per_day, confidence, market_value} =
      case PriceSnapshot.fetch_price(snapshot, market_item.wowhead_id) do
        {:ok, item_price} ->
          {price_for_basis(item_price, price_basis), item_price.sold_per_day,
           item_price.sale_confidence_pct, item_price.market_value_copper}

        :error ->
          {nil, nil, nil, nil}
      end

    %RecipeMarketResult{
      market_item: market_item,
      price_copper: price,
      sold_per_day: sold_per_day,
      sale_confidence_pct: confidence,
      profit_copper: profit_copper(price, RecipeMarketItem.acquire_cost_copper(market_item)),
      market_value_copper: market_value,
      patterns: Map.get(patterns_by_wowhead_id, market_item.wowhead_id, [])
    }
  end

  @doc """
  The sum of every checked item's own known gold acquire cost, for the
  map panel's "total cost if you buy all of them" line — same spirit
  as `WritShoppingList.total_reputation/2`. Items with no known gold
  cost (a currency/item barter, or simply unknown) are skipped rather
  than treated as free — `nil` would misrepresent "no total" as "free,"
  so the sum only ever reflects the items it could actually price.
  """
  @spec total_acquire_cost_copper([RecipeMarketItem.t()]) :: non_neg_integer()
  def total_acquire_cost_copper(market_items) do
    market_items
    |> Enum.map(&RecipeMarketItem.acquire_cost_copper/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.sum()
  end

  @doc """
  A TSM group-import string (see `TsmGroupExport`'s own doc for the
  exact format) listing every one of `results`' own recipe items
  (`market_item.wowhead_id` — the purchasable "Pattern: X"/"Plans: X"
  item itself, never the crafted item it teaches), deduplicated. A
  visitor asked for this directly, to flip a filtered set of cheap
  recipes: buy them, then drag the freshly-imported group into their
  own existing "Sell" operation group in TSM (TSM's own import always
  creates a brand-new group — there's no "import into Sell" path, see
  `TsmGroupExport`).
  """
  @spec tsm_group_import_string([RecipeMarketResult.t()], String.t()) :: String.t()
  def tsm_group_import_string(results, group_name \\ "Recipe Market Flip") do
    wowhead_ids = Enum.map(results, & &1.market_item.wowhead_id)
    TsmGroupExport.to_import_string(group_name, wowhead_ids)
  end

  defp price_for_basis(%{price_copper: v}, :region_avg), do: v
  defp price_for_basis(%{recent_value_copper: v}, :recent), do: v

  # (price after the 5% AH cut) - acquire cost — `nil` whenever either
  # side is, never a fabricated number from an unpriced currency/item
  # cost (`acquire_cost_copper/1` already returns `nil` for those) or
  # an unseen AH price.
  defp profit_copper(price, acquire_cost)
       when is_integer(price) and is_integer(acquire_cost) do
    round(price * (1 - @ah_cut_pct)) - acquire_cost
  end

  defp profit_copper(_price, _acquire_cost), do: nil

  # Every pattern across every profession whose own recipe_cost_item
  # matches a market item's wowhead_id — almost always one hit, never
  # assumed to be exactly one (two professions can share a recipe).
  defp patterns_by_recipe_cost_item_id do
    ProfitComputation.known_profession_slugs()
    |> Enum.flat_map(&catalog_gateway().list_patterns/1)
    |> Enum.filter(& &1.recipe_cost_item)
    |> Enum.group_by(& &1.recipe_cost_item.wowhead_id)
  end

  defp catalog_gateway do
    Application.get_env(
      :recipe_finder,
      :catalog_repository_gateway,
      WowForeverRecipeFinder.Gateways.EctoCatalogRepositoryGateway
    )
  end

  defp recipe_market_gateway do
    Application.get_env(
      :recipe_finder,
      :recipe_market_repository_gateway,
      WowForeverRecipeFinder.Gateways.EctoRecipeMarketRepositoryGateway
    )
  end
end
