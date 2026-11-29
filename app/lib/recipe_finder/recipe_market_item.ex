defmodule WowForeverRecipeFinder.RecipeMarketItem do
  @moduledoc """
  A purchasable recipe/pattern item (the same item as a `Pattern`'s own
  `recipe_cost_item`, by `wowhead_id`) with real acquisition data: its
  vendor gold/currency/item cost (if any), purchase conditions (e.g. a
  reputation requirement), and every known location to buy, loot, or
  quest for it. Captured separately from the main catalog scrape — see
  docs/DATA_SOURCES.md § Recipe Market and docs/PRD.md § 7.14.

  **Not every recipe item here has real data.** `capture_status`
  records exactly why: `:captured` means every field below reflects a
  real Wowhead page; `:skipped_drop` and `:skipped_unknown_source`
  mean this item was deliberately not looked up at all (a drop recipe
  has no gold cost or single location to capture; an item whose
  pattern has no recorded source category can't be looked up
  meaningfully); `:no_seller_on_wowhead`/`:no_source_on_wowhead` mean
  the page WAS read but had nothing to find. None of these is a
  fabricated zero — a `nil`/`[]` field always means "not known," never
  "free" or "nowhere."
  """

  alias WowForeverRecipeFinder.RecipeMarketLocation

  @enforce_keys [:wowhead_id, :display_name, :capture_status]
  defstruct [
    :wowhead_id,
    :display_name,
    :source,
    :vendor_price_copper,
    :capture_status,
    vendor_currency_cost: [],
    vendor_item_cost: [],
    purchase_conditions: [],
    quest_ids: [],
    locations: []
  ]

  @type capture_status ::
          :captured
          | :skipped_drop
          | :skipped_unknown_source
          | :no_seller_on_wowhead
          | :no_source_on_wowhead

  @type currency_cost :: %{currency_id: pos_integer(), amount: pos_integer()}
  @type item_cost :: %{item_id: pos_integer(), amount: pos_integer()}

  @type t :: %__MODULE__{
          wowhead_id: pos_integer(),
          display_name: String.t(),
          source: :vendor | :drop | :quest | nil,
          # The cheapest known gold price across every seller — `nil`
          # whenever the cost is a currency/item barter instead (or
          # simply unknown), never a fabricated gold figure for a
          # currency-only purchase.
          vendor_price_copper: non_neg_integer() | nil,
          vendor_currency_cost: [currency_cost()],
          vendor_item_cost: [item_cost()],
          purchase_conditions: [String.t()],
          quest_ids: [pos_integer()],
          capture_status: capture_status(),
          locations: [RecipeMarketLocation.t()]
        }
end
