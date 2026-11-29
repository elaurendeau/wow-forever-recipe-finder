defmodule WowForeverRecipeFinder.Gateways.Schema.RecipeMarketItem do
  @moduledoc """
  Ecto-backed persistence shape for a recipe market item row. See
  docs/CODE_STYLE.md § Clean Architecture and docs/SCHEMA.md §
  Recipe Market.
  """

  use Ecto.Schema

  schema "recipe_market_item" do
    field :wowhead_id, :integer
    field :display_name, :string
    field :source, :string
    field :vendor_price_copper, :integer
    field :vendor_currency_cost, {:array, :map}
    field :vendor_item_cost, {:array, :map}
    field :purchase_conditions, {:array, :string}
    field :quest_ids, {:array, :integer}
    field :capture_status, :string
    field :locations, {:array, :map}

    timestamps(type: :utc_datetime)
  end
end
