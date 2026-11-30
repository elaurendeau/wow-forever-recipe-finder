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

  @type acquire_method :: :gold | :currency | :item | :drop | :quest | :pending

  @doc """
  The *kind* of acquisition this item is known for, independent of
  whether a gold-equivalent cost is known for it (see
  `acquire_cost_copper/1` for that) — used for the Method filter
  dropdown and column, same priority order the Acquire column's own
  display logic already used: a known gold price always wins, then a
  currency cost, then an item barter, then a confirmed-free source
  (`:drop` and `:quest` kept as two separate buckets, not merged —
  farming a mob and completing a quest are different things to go do,
  even though neither costs gold). Everything else (never looked up,
  or looked up and found nothing) is `:pending` — a single coarse
  bucket for filtering; the page's own display text keeps the
  finer-grained `capture_status` reasons, this never collapses those
  for display, only for filtering.
  """
  @spec acquire_method(t()) :: acquire_method()
  def acquire_method(%__MODULE__{vendor_price_copper: v}) when is_integer(v), do: :gold
  def acquire_method(%__MODULE__{vendor_currency_cost: cc}) when cc != [], do: :currency
  def acquire_method(%__MODULE__{vendor_item_cost: ic}) when ic != [], do: :item
  def acquire_method(%__MODULE__{source: :drop}), do: :drop
  def acquire_method(%__MODULE__{source: :quest}), do: :quest
  def acquire_method(%__MODULE__{}), do: :pending

  @doc """
  The acquisition cost in gold terms — the vendor's own gold price
  when there is one, `0` for a confirmed-free drop/quest source, and
  `nil` whenever the only known cost is a currency/item barter (no
  gold-equivalent value is known for those) or nothing was ever
  captured. Never a fabricated number.
  """
  @spec acquire_cost_copper(t()) :: non_neg_integer() | nil
  def acquire_cost_copper(%__MODULE__{} = item) do
    case acquire_method(item) do
      :gold -> item.vendor_price_copper
      method when method in [:drop, :quest] -> 0
      _unknown_gold_value -> nil
    end
  end

  @doc """
  Every distinct zone id this item has a known location in — an item
  can have several locations (several sellers, or separate
  Alliance/Horde quest versions), possibly across different zones, so
  this is a list, not a single value. `[]` for an item with no known
  location at all, never a guess. Used by the Zone filter/column;
  resolving an id to a real zone *name* needs the `WorldMap`, so that
  happens in the LiveView layer (`RecipeMarketMapPlacement`), not here
  — this module has no gateway dependency.
  """
  @spec zone_ids(t()) :: [integer()]
  def zone_ids(%__MODULE__{locations: locations}) do
    locations
    |> Enum.map(& &1.zone_id)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  @type stock_status :: :limited | :unlimited | :unknown

  @doc """
  Whether this item's vendor stock is known to be capped (Wowhead's
  own "Limited Supply" tag — restocks over time, can sell out) —
  aggregated across every location, since different sellers of the
  same item can have different stock status. `:limited` if *any*
  location is known limited (a real "watch out, this one can run out"
  signal even if another seller isn't); `:unlimited` only once every
  location with a recorded value says so; `:unknown` when no location
  has a recorded value either way. Never a guess at an unrecorded
  location's status.
  """
  @spec stock_status(t()) :: stock_status()
  def stock_status(%__MODULE__{locations: locations}) do
    cond do
      Enum.any?(locations, &(&1.limited_stock == true)) -> :limited
      Enum.any?(locations, &(&1.limited_stock == false)) -> :unlimited
      true -> :unknown
    end
  end

  @type faction_category :: RecipeMarketLocation.faction() | :unknown

  @doc """
  Every faction this item is known buyable/gettable by, aggregated
  across every location — a recipe sold by both an Alliance vendor and
  a separate Horde vendor (or a neutral/both-factions NPC) belongs to
  both `:alliance` and `:horde` at once, same "can have more than one"
  shape as `zone_ids/1`. `[:unknown]` only when NONE of this item's
  locations have a recorded faction at all (either no locations, or
  every location's own `friendly_to` is `[]`) — an explicit, selectable
  category (same convention as `stock_status/1`'s `:unknown`), never
  silently merged into "accessible to everyone" or dropped.
  """
  @spec factions(t()) :: [faction_category(), ...]
  def factions(%__MODULE__{locations: locations}) do
    case locations |> Enum.flat_map(& &1.friendly_to) |> Enum.uniq() |> Enum.sort() do
      [] -> [:unknown]
      known -> known
    end
  end
end
