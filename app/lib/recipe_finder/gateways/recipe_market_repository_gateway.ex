defmodule WowForeverRecipeFinder.Gateways.RecipeMarketRepositoryGateway do
  @moduledoc """
  What the application needs from recipe-market storage, per
  docs/CODE_STYLE.md § SOLID (Dependency Inversion) and
  docs/ARCHITECTURE.md § Anti-Corruption Layer. The real
  implementation is `EctoRecipeMarketRepositoryGateway`.
  """

  alias WowForeverRecipeFinder.RecipeMarketItem

  @doc "Every recipe market item this app has, captured or not (see `RecipeMarketItem.capture_status`), as plain structs."
  @callback list_items() :: [RecipeMarketItem.t()]
end
