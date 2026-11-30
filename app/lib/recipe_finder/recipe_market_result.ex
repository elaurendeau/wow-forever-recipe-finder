defmodule WowForeverRecipeFinder.RecipeMarketResult do
  @moduledoc """
  A `RecipeMarketItem` joined against a `PriceSnapshot` (for its own
  current AH figures) and the main catalog (for which pattern(s) it
  teaches) — see docs/PRD.md § 7.14.
  """

  alias WowForeverRecipeFinder.{Pattern, RecipeMarketItem}

  @enforce_keys [:market_item]
  defstruct [
    :market_item,
    :price_copper,
    :sold_per_day,
    :sale_confidence_pct,
    :profit_copper,
    :market_value_copper,
    patterns: []
  ]

  @type t :: %__MODULE__{
          market_item: RecipeMarketItem.t(),
          # This item's own AH figures, under the visitor's chosen
          # price basis — `nil` whenever it's never been seen on the
          # AH in this snapshot, never a fabricated figure.
          price_copper: non_neg_integer() | nil,
          sold_per_day: float() | nil,
          sale_confidence_pct: float() | nil,
          # (price after the 5% AH cut) - `RecipeMarketItem.acquire_cost_copper/1`
          # — `nil` whenever either side is, never a fabricated number
          # from an unpriced currency/item cost or an unseen AH price.
          profit_copper: integer() | nil,
          # TSM's own "Market Value" (a 14-day weighted average,
          # favoring the most recent ~3 days) — always this figure
          # regardless of the visitor's chosen Sell basis, as a
          # steadier reference to sanity-check a Sell price against
          # before treating it as a real trend. `nil` whenever the
          # export's `AUCTIONDB_REGION_STAT` table doesn't cover this
          # item (see `ItemPrice`'s own doc).
          market_value_copper: non_neg_integer() | nil,
          # Every pattern (across every profession) this item teaches
          # — almost always one, but never assumed to be exactly one.
          patterns: [Pattern.t()]
        }
end
