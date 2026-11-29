defmodule WowForeverRecipeFinder.Repo.Migrations.CreateRecipeMarketItems do
  use Ecto.Migration

  @moduledoc """
  See docs/SCHEMA.md § Recipe Market and docs/PRD.md § 7.14 for the
  rationale. Static, shared reference data, same as the other catalog
  tables — one row per purchasable recipe/pattern item this app has
  real acquisition data for (a subset of `pattern.recipe_cost_item`),
  with every currency/item/condition/location field stored as the
  captured JSON shape directly rather than fully normalized, same
  pragmatic choice already made for `pattern.recipe_cost_item` itself.
  """

  def change do
    create table(:recipe_market_item) do
      add :wowhead_id, :integer, null: false
      add :display_name, :string, null: false
      # nil when the catalog itself has no source category for the
      # pattern this item teaches (168 real cases) — never guessed.
      add :source, :string
      add :vendor_price_copper, :integer
      add :vendor_currency_cost, {:array, :map}, null: false, default: []
      add :vendor_item_cost, {:array, :map}, null: false, default: []
      add :purchase_conditions, {:array, :string}, null: false, default: []
      add :quest_ids, {:array, :integer}, null: false, default: []
      # captured | skipped_drop | skipped_unknown_source |
      # no_seller_on_wowhead | no_source_on_wowhead — see
      # docs/DATA_SOURCES.md for what each one means.
      add :capture_status, :string, null: false
      add :locations, {:array, :map}, null: false, default: []

      timestamps(type: :utc_datetime)
    end

    create unique_index(:recipe_market_item, [:wowhead_id])
  end
end
