defmodule WowForeverRecipeFinder.RecipeMarketLocation do
  @moduledoc """
  One NPC/spot where a `RecipeMarketItem` can be bought or turned in
  for — a vendor sale, a quest start/end, or both at once (`role`,
  since a quest-giver can also sell the same item). Mirrors
  `WritHandIn`'s own `zone_id`/`way_x`/`way_y` shape so
  `RecipeMarketMapPlacement` can place it on the same `WorldMap`
  canvas — but unlike a writ's single hand-in, one item can have many
  of these: several sellers, or separate Alliance/Horde quest
  versions. See docs/DATA_SOURCES.md § Recipe Market for provenance.

  `zone_id`/`way_x`/`way_y` are all `nil` together for a real location
  Wowhead itself has no map point for (dungeon and Darkmoon Faire
  NPCs) — still a real location, just never placed on the map; see
  `RecipeMarketMapPlacement.placed?/2`.
  """

  @enforce_keys [:friendly_to, :role]
  defstruct [
    :npc_id,
    :npc_name,
    :zone_id,
    :way_x,
    :way_y,
    :quest_id,
    :quest_name,
    :price_copper,
    :limited_stock,
    friendly_to: [],
    role: []
  ]

  @type role :: :start | :end | :vendor
  @type faction :: :alliance | :horde

  @type t :: %__MODULE__{
          npc_id: pos_integer() | nil,
          npc_name: String.t() | nil,
          zone_id: integer() | nil,
          way_x: float() | nil,
          way_y: float() | nil,
          quest_id: pos_integer() | nil,
          quest_name: String.t() | nil,
          # This location's own price, which can differ slightly
          # seller-to-seller — never assumed equal to the item's own
          # `vendor_price_copper` (the cheapest across all sellers).
          price_copper: non_neg_integer() | nil,
          limited_stock: boolean() | nil,
          friendly_to: [faction()],
          role: [role()]
        }
end
