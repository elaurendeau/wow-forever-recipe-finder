defmodule WowForeverRecipeFinder.ProfitResult do
  @moduledoc """
  A `Pattern` joined against a `PriceSnapshot` — the row the UI renders.
  See docs/PRD.md § 7.3. A field is `nil` (never a fabricated zero) when
  the underlying data to compute it is missing — see
  `missing_data_reasons` and docs/ARCHITECTURE.md § Validate at the
  Boundary, Fail Loudly.

  **`price_copper` and every reagent price feeding `mat_cost_copper`
  follow whichever `ProfitComputation.price_basis/0` the visitor picked**
  (DB Recent Value or Region Sale Avg, DB Recent by default) — this
  struct doesn't carry which basis produced it; the caller already knows,
  since it's the same basis for every result in a given render. See
  `ProfitComputation`'s own moduledoc for why both sides (sale price and
  reagent cost) always use the same basis rather than mixing them.
  """

  alias WowForeverRecipeFinder.Pattern

  @enforce_keys [:pattern, :missing_data_reasons]
  defstruct [
    :pattern,
    :price_copper,
    :sold_per_day,
    :sale_confidence_pct,
    :mat_cost_copper,
    :net_profit_per_unit_copper,
    :profit_pct,
    :missing_data_reasons,
    :market_value_copper,
    reagent_breakdown: []
  ]

  @type missing_data_reason ::
          :no_item_id | :no_sale_data | :no_reagents_found | :missing_reagent_price

  @typedoc "One reagent line for the Cost column's hover tooltip — see docs/PRD.md § 7.3."
  @type reagent_line :: %{
          display_name: String.t(),
          quantity: pos_integer(),
          unit_price_copper: non_neg_integer() | nil,
          line_total_copper: non_neg_integer() | nil
        }

  @type t :: %__MODULE__{
          pattern: Pattern.t(),
          price_copper: non_neg_integer() | nil,
          sold_per_day: float() | nil,
          sale_confidence_pct: float() | nil,
          mat_cost_copper: non_neg_integer() | nil,
          net_profit_per_unit_copper: integer() | nil,
          profit_pct: float() | nil,
          missing_data_reasons: [missing_data_reason()],
          # TSM's own "Market Value" (a 14-day weighted average,
          # favoring the most recent ~3 days) — always this figure
          # regardless of which `price_basis` was chosen for
          # `price_copper`, since it's a fixed reference point for
          # sanity-checking a possibly-sporadic sell price, not another
          # basis choice. `nil` whenever this item isn't covered by the
          # export's `AUCTIONDB_REGION_STAT` table — see `ItemPrice`'s
          # own doc.
          market_value_copper: non_neg_integer() | nil,
          reagent_breakdown: [reagent_line()]
        }

  @spec profitable?(t()) :: boolean()
  def profitable?(%__MODULE__{net_profit_per_unit_copper: nil}), do: false
  def profitable?(%__MODULE__{net_profit_per_unit_copper: profit}), do: profit > 0
end
