defmodule WowForeverRecipeFinder.RecipeMarketCatalogSeeder do
  @moduledoc """
  Loads the Recipe Market catalog from a Wowhead-sourced capture JSON
  file (see docs/PRD.md § 7.14 and docs/DATA_SOURCES.md § Recipe
  Market for provenance and shape) into Postgres. Used by
  `priv/repo/seeds.exs` and safe to re-run: each run atomically
  replaces the whole table — same "replace atomically" rule as
  `CatalogSeeder`/`WritCatalogSeeder`/`CrateCatalogSeeder`.

  Every `vendor_currency_cost`/`vendor_item_cost`/`locations` entry is
  passed straight through as the capture's own JSON shape (string
  keys) — the Ecto `:map`/`{:array, :map}` columns store it verbatim;
  `EctoRecipeMarketRepositoryGateway` is where this gets converted to
  atom-keyed domain structs, not here.
  """

  alias WowForeverRecipeFinder.Repo
  alias WowForeverRecipeFinder.Gateways.Schema.RecipeMarketItem

  @spec load_from_file!(Path.t()) :: :ok
  def load_from_file!(path) do
    path
    |> File.read!()
    |> Jason.decode!()
    |> load!()

    :ok
  end

  defp load!(%{"items" => items}) do
    Repo.transaction(fn ->
      Repo.delete_all(RecipeMarketItem)
      Enum.each(items, fn {wowhead_id, attrs} -> insert_item!(wowhead_id, attrs) end)
    end)
  end

  defp insert_item!(wowhead_id, attrs) do
    Repo.insert!(%RecipeMarketItem{
      wowhead_id: String.to_integer(wowhead_id),
      display_name: attrs["display_name"],
      source: attrs["source"],
      vendor_price_copper: attrs["vendor_price_copper"],
      vendor_currency_cost: attrs["vendor_currency_cost"] || [],
      vendor_item_cost: attrs["vendor_item_cost"] || [],
      purchase_conditions: attrs["purchase_conditions"] || [],
      quest_ids: attrs["quest_ids"] || [],
      capture_status: attrs["capture_status"],
      locations: attrs["locations"] || []
    })
  end
end
