defmodule WowForeverRecipeFinder.Gateways.EctoRecipeMarketRepositoryGateway do
  @moduledoc """
  The real, Postgres-backed implementation of
  `RecipeMarketRepositoryGateway`. Converts `Gateways.Schema.*` rows
  (whose `:map`/`{:array, :map}` columns always deserialize with
  string keys) into plain `WowForeverRecipeFinder.*` domain structs
  with atom keys at this boundary — nothing past this module ever
  sees an `Ecto.Schema` struct, or a string-keyed map, for the recipe
  market. See docs/CODE_STYLE.md § Clean Architecture.
  """

  @behaviour WowForeverRecipeFinder.Gateways.RecipeMarketRepositoryGateway

  alias WowForeverRecipeFinder.Repo
  alias WowForeverRecipeFinder.{RecipeMarketItem, RecipeMarketLocation}
  alias WowForeverRecipeFinder.Gateways.Schema

  @impl true
  def list_items do
    Schema.RecipeMarketItem
    |> Repo.all()
    |> Enum.map(&to_domain/1)
  end

  defp to_domain(%Schema.RecipeMarketItem{} = row) do
    %RecipeMarketItem{
      wowhead_id: row.wowhead_id,
      display_name: row.display_name,
      source: parse_source(row.source),
      vendor_price_copper: row.vendor_price_copper,
      vendor_currency_cost: Enum.map(row.vendor_currency_cost, &to_currency_cost/1),
      vendor_item_cost: Enum.map(row.vendor_item_cost, &to_item_cost/1),
      purchase_conditions: row.purchase_conditions,
      quest_ids: row.quest_ids,
      capture_status: parse_capture_status!(row.capture_status),
      locations: Enum.map(row.locations, &to_location/1)
    }
  end

  defp to_currency_cost(%{"currency_id" => currency_id, "amount" => amount}),
    do: %{currency_id: currency_id, amount: amount}

  defp to_item_cost(%{"item_id" => item_id, "amount" => amount}),
    do: %{item_id: item_id, amount: amount}

  defp to_location(map) do
    %RecipeMarketLocation{
      npc_id: map["npc_id"],
      npc_name: map["npc_name"],
      zone_id: map["zone_id"],
      way_x: map["way_x"] && map["way_x"] * 1.0,
      way_y: map["way_y"] && map["way_y"] * 1.0,
      quest_id: map["quest_id"],
      quest_name: map["quest_name"],
      price_copper: map["price_copper"],
      limited_stock: map["limited_stock"],
      friendly_to: Enum.map(map["friendly_to"] || [], &parse_faction!/1),
      role: Enum.map(map["role"] || [], &parse_role!/1)
    }
  end

  defp parse_source(nil), do: nil
  defp parse_source("vendor"), do: :vendor
  defp parse_source("drop"), do: :drop
  defp parse_source("quest"), do: :quest

  defp parse_source(other),
    do: raise(ArgumentError, "unknown recipe market source: #{inspect(other)}")

  defp parse_capture_status!("captured"), do: :captured
  defp parse_capture_status!("skipped_drop"), do: :skipped_drop
  defp parse_capture_status!("skipped_unknown_source"), do: :skipped_unknown_source
  defp parse_capture_status!("no_seller_on_wowhead"), do: :no_seller_on_wowhead
  defp parse_capture_status!("no_source_on_wowhead"), do: :no_source_on_wowhead

  defp parse_capture_status!(other),
    do: raise(ArgumentError, "unknown recipe market capture_status: #{inspect(other)}")

  defp parse_faction!("alliance"), do: :alliance
  defp parse_faction!("horde"), do: :horde
  defp parse_faction!(other), do: raise(ArgumentError, "unknown faction: #{inspect(other)}")

  defp parse_role!("start"), do: :start
  defp parse_role!("end"), do: :end
  defp parse_role!("vendor"), do: :vendor

  defp parse_role!(other),
    do: raise(ArgumentError, "unknown recipe market location role: #{inspect(other)}")
end
