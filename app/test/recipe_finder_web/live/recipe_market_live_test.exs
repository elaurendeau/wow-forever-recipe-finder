defmodule WowForeverRecipeFinderWeb.RecipeMarketLiveTest do
  @moduledoc """
  Outside-in integration test per docs/ELIXIR_TEST_MANIFESTO.md: mounts
  the real LiveView, uploads a real TSM export fixture, and asserts on
  rendered HTML. Covers the page's own real behavior — the table
  renders fully before any upload (acquisition data doesn't need a
  snapshot), the AH columns populate after one, the locations popup,
  and the uncaptured-item label — not the underlying join/filter math
  itself, which `recipe_market_test.exs`/`recipe_market_filter_test.exs`
  already cover as pure unit tests.
  """
  use WowForeverRecipeFinderWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias WowForeverRecipeFinder.{CatalogSeeder, RecipeMarketCatalogSeeder}

  @catalog_fixture Path.join([__DIR__, "..", "..", "fixtures", "catalog", "sample_leveling.json"])
  @recipe_market_fixture Path.join([
                           __DIR__,
                           "..",
                           "..",
                           "fixtures",
                           "recipe_market",
                           "sample_recipe_market.json"
                         ])
  @bulk_recipe_market_fixture Path.join([
                                __DIR__,
                                "..",
                                "..",
                                "fixtures",
                                "recipe_market",
                                "bulk_recipe_market.json"
                              ])
  @tsm_fixture Path.join([__DIR__, "..", "..", "fixtures", "tsm_export", "leveling_path.lua"])

  setup do
    :ok = CatalogSeeder.load_from_file!(@catalog_fixture)
    :ok = RecipeMarketCatalogSeeder.load_from_file!(@recipe_market_fixture)
    :ok
  end

  defp upload_tsm_export(view) do
    export = File.read!(@tsm_fixture)

    file =
      file_input(view, "form[phx-submit=process_upload]", :tsm_export, [
        %{name: "AppData.lua", content: export, type: "text/x-lua"}
      ])

    render_upload(file, "AppData.lua")
    view |> form("form[phx-submit=process_upload]", %{}) |> render_submit()
  end

  test "renders the full table before any upload — acquisition data doesn't need a snapshot",
       %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/recipe-market")

    assert html =~ "Pattern: Later Robe"
    assert html =~ "Later Robe (Tailoring, skill 15)"
    assert html =~ "10s 0c"
    assert html =~ "Recipe: Uncaptured Item"
    assert html =~ "No seller found"
  end

  test "the Upload button pulses before any upload, shows an Uploading label, and stops pulsing after",
       %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/recipe-market")

    assert html =~ "rf-upload-pulse"
    assert html =~ ~s(phx-disable-with="Uploading…")

    html = upload_tsm_export(view)

    refute html =~ "rf-upload-pulse"
  end

  test "Buy/Sell column headers, a Zone column, and a Limited column", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/recipe-market")

    headers =
      Floki.parse_document!(html)
      |> Floki.find("thead tr:first-child th")
      |> Enum.map(&(Floki.text(&1) |> String.trim()))

    assert "Buy" in headers
    assert Enum.any?(headers, &String.starts_with?(&1, "Sell"))
    refute "Cost" in headers
    refute "Price" in headers

    rows = Floki.parse_document!(html) |> Floki.find("table.rf-table tbody tr")

    later_robe_row = Enum.find(rows, &(Floki.text(&1) =~ "Later Robe"))
    assert Floki.text(later_robe_row) =~ "Durotar"
    assert Floki.text(later_robe_row) =~ "Limited"

    uncaptured_row = Enum.find(rows, &(Floki.text(&1) =~ "Uncaptured"))
    # No known location at all → no zone, no stock status — both "—".
    assert Floki.find(uncaptured_row, "td") |> Enum.map(&Floki.text/1) |> Enum.count(&(&1 == "—")) >
             0
  end

  test "zone filter", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/recipe-market")

    html =
      view
      |> form("#filter-form", %{filter: %{zones: ["14"]}})
      |> render_change()

    assert html =~ "Pattern: Later Robe"
    # "Uncaptured" has no known location, so it always passes any zone
    # filter — same "unknown bypasses" rule as Source elsewhere.
    assert html =~ "Recipe: Uncaptured Item"

    html =
      view
      |> form("#filter-form", %{filter: %{zones: []}})
      |> render_change()

    refute html =~ "Pattern: Later Robe"
    assert html =~ "Recipe: Uncaptured Item"
  end

  test "faction filter", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/recipe-market")

    html =
      view
      |> form("#filter-form", %{filter: %{factions: ["horde"]}})
      |> render_change()

    assert html =~ "Pattern: Later Robe"
    # Unlike Zone's "unknown bypasses" rule, Faction's "unknown" is its
    # own explicit, selectable bucket (same convention as Method's
    # "pending" and Limited's "unknown") — an item with no recorded
    # faction at all does NOT automatically pass a Horde-only filter.
    refute html =~ "Recipe: Uncaptured Item"

    html =
      view
      |> form("#filter-form", %{filter: %{factions: ["horde", "unknown"]}})
      |> render_change()

    assert html =~ "Pattern: Later Robe"
    assert html =~ "Recipe: Uncaptured Item"
  end

  test "Faction column shows every faction a recipe is known accessible by", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/recipe-market")

    assert html =~ "Horde"
    assert html =~ "Unknown"
  end

  test "stock status filter", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/recipe-market")

    html =
      view
      |> form("#filter-form", %{filter: %{stock_statuses: ["unknown"]}})
      |> render_change()

    refute html =~ "Pattern: Later Robe"
    assert html =~ "Recipe: Uncaptured Item"
  end

  test "no active-filters banner on a fresh page load (every filter at its default)", %{
    conn: conn
  } do
    {:ok, _view, html} = live(conn, ~p"/recipe-market")

    refute html =~ "Showing a filtered subset"
  end

  test "narrowing Method shows the active-filters banner, naming the narrowed dimension", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, ~p"/recipe-market")

    html =
      view
      |> form("#filter-form", %{filter: %{acquire_methods: ["gold"]}})
      |> render_change()

    assert html =~ "Showing a filtered subset"
    assert html =~ "Method 1/"
  end

  test "\"Clear all filters\" resets every dimension and hides the banner again", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/recipe-market")

    html =
      view
      |> form("#filter-form", %{filter: %{search: "heavy", acquire_methods: ["gold"]}})
      |> render_change()

    assert html =~ "Showing a filtered subset"

    html = view |> element("button", "Clear all filters") |> render_click()

    refute html =~ "Showing a filtered subset"
    assert html =~ "Recipe: Uncaptured Item"
  end

  test "AH columns populate after an upload, under the chosen price basis", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/recipe-market")
    html = upload_tsm_export(view)

    # item 9304: Recent Value 1900c = 19s 0c (default basis)
    assert html =~ "19s 0c"

    html = view |> element("button.rf-side-chip", "Region Sale Avg") |> render_click()

    # Region Sale Avg for 9304 is 2000c = 20s 0c — different, proving
    # the switch actually recomputed rather than just relabeling.
    assert html =~ "20s 0c"
    refute html =~ "19s 0c"
  end

  test "Market Avg column shows TSM's own Market Value, independent of the chosen price basis", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, ~p"/recipe-market")
    html = upload_tsm_export(view)

    # item 9304's AUCTIONDB_REGION_STAT row: regionMarketValue "21K" =
    # 2100 copper = 21s 0c. Stays the same across a basis switch, since
    # it's TSM's own figure, not derived from @price_basis at all.
    assert html =~ "21s 0c"

    html = view |> element("button.rf-side-chip", "Region Sale Avg") |> render_click()

    assert html =~ "21s 0c"
  end

  test "sorting by Market Avg", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/recipe-market")
    upload_tsm_export(view)

    html = view |> element("th", "Market Avg") |> render_click()

    assert html =~ "Market Avg ▼"
  end

  test "clicking Locations opens a popup with a real copyable /way waypoint", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/recipe-market")

    html =
      view
      |> element("button[phx-value-wowhead_id='9304']")
      |> render_click()

    assert html =~ "Pattern: Later Robe — Locations"
    assert html =~ "Test Vendor"
    assert html =~ "Durotar"
    assert html =~ ~r/data-copy="\/way Durotar 50 50"/

    html = view |> element(".rf-shopping-popup-close") |> render_click()
    refute html =~ "rf-shopping-popup"
  end

  test "a limited-stock location shows a pill next to its price, an unlimited one doesn't", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, ~p"/recipe-market")

    html =
      view
      |> element("button[phx-value-wowhead_id='9304']")
      |> render_click()

    assert html =~ "Test Vendor"
    assert html =~ "Unlimited Vendor"

    [test_vendor_block, unlimited_vendor_block] =
      html
      |> String.split("rf-shopping-group-header")
      |> Enum.drop(1)

    assert test_vendor_block =~ "Limited stock"
    refute unlimited_vendor_block =~ "Limited stock"
  end

  test "Method/Cost columns and the Profit column, computed from price and acquire cost", %{
    conn: conn
  } do
    {:ok, view, html} = live(conn, ~p"/recipe-market")

    # Before any upload: Method/Cost render from captured data alone,
    # Profit is blank (no AH price yet to compute it from).
    assert html =~ "Gold"
    assert html =~ "10s 0c"

    html = upload_tsm_export(view)

    # item 9304: round(1900 * 0.95) - 1000 = 805 copper = 8s 5c
    assert html =~ "8s 5c"
  end

  test "checking a recipe's row adds a numbered badge and marks its pin checked on the map", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, ~p"/recipe-market")

    html =
      view
      |> element("input[type=checkbox][phx-value-id='9304']")
      |> render_click()

    assert html =~ ~r/<span class="rf-writ-number">1<\/span>/

    html = view |> element(".rf-map-fab") |> render_click()

    assert html =~ "1 checked item(s) on the map"
    assert html =~ ~r/class="rf-map-pin checked"/
  end

  test "clicking a checked pin shows its recipe(s) and a copyable /way command", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/recipe-market")

    view |> element("input[type=checkbox][phx-value-id='9304']") |> render_click()
    view |> element(".rf-map-fab") |> render_click()

    html = view |> element("g[id='wm-pin-npc-42']") |> render_click()

    assert html =~ "Test Vendor"
    assert html =~ "Pattern: Later Robe"
    assert html =~ ~r/data-copy="\/way Durotar 50 50"/
  end

  test "opening Locations closes an open map popup, and vice versa", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/recipe-market")

    html = view |> element(".rf-map-fab") |> render_click()
    assert html =~ ~s(class="rf-map-popup")

    html = view |> element("button[phx-value-wowhead_id='9304']") |> render_click()
    refute html =~ ~s(class="rf-map-popup")
    assert html =~ ~s(class="rf-shopping-popup")

    html = view |> element(".rf-map-fab") |> render_click()
    refute html =~ ~s(class="rf-shopping-popup")
    assert html =~ ~s(class="rf-map-popup")
  end

  test "acquire method filter", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/recipe-market")

    html =
      view
      |> form("#filter-form", %{filter: %{acquire_methods: ["pending"]}})
      |> render_change()

    assert html =~ "Recipe: Uncaptured Item"
    refute html =~ "Pattern: Later Robe"
  end

  test "restores a filter from the visitor's own browser storage on mount", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/recipe-market")

    stored =
      Jason.encode!(%{
        "search" => "Later Robe",
        "acquire_methods" => ["gold"],
        "sort_by" => "price",
        "sort_dir" => "desc"
      })

    html = render_hook(view, "restore_filter", %{"filter" => stored})

    assert html =~ ~s(value="Later Robe")
    assert html =~ "Pattern: Later Robe"
    refute html =~ "Recipe: Uncaptured Item"
  end

  test "an invalid/corrupted stored filter is ignored rather than crashing the page", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, ~p"/recipe-market")

    html = render_hook(view, "restore_filter", %{"filter" => "not valid json"})

    assert html =~ "Pattern: Later Robe"
    assert html =~ "Recipe: Uncaptured Item"
  end

  test "the method filter's checkboxes survive an unrelated filter change while the dropdown is closed",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/recipe-market")

    # Narrow to just "pending" (dropdown open), same as the dedicated
    # method-filter test above.
    view |> form("#filter-form", %{filter: %{acquire_methods: ["pending"]}}) |> render_change()

    # Close the dropdown — a real user closes it before doing anything
    # else — then change something unrelated (search). This used to
    # silently reset acquire_methods back to every method, because the
    # checkboxes were removed from the DOM (and so from the submitted
    # form) whenever the dropdown was closed.
    view |> element("#method-filter-dropdown .rf-th-dropdown-close") |> render_click()

    html =
      view
      |> form("#filter-form", %{filter: %{search: "Uncaptured"}})
      |> render_change()

    assert html =~ "Recipe: Uncaptured Item"
    # "Pattern: Later Robe" doesn't match the search anyway, but the
    # real assertion is that the method filter is STILL just "pending"
    # — shown by the counter next to the column header.
    assert html =~ "(1/6)"
  end

  test "cost filter is a ceiling — a gold-priced item over it is excluded", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/recipe-market")

    html =
      view
      |> form("#filter-form", %{filter: %{max_cost_copper: "500"}})
      |> render_change()

    refute html =~ "Pattern: Later Robe"
  end

  test "search filters by recipe name", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/recipe-market")

    html =
      view
      |> form("#filter-form", %{filter: %{search: "Later Robe"}})
      |> render_change()

    assert html =~ "Pattern: Later Robe"
    refute html =~ "Recipe: Uncaptured Item"
  end

  test "\"Copy as TSM Group\" lists every currently-matching recipe item's own id", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/recipe-market")

    html = render(view)

    assert html =~ "group:Recipe Market Flip,i:9304,i:9999"

    html =
      view
      |> form("#filter-form", %{filter: %{search: "Later Robe"}})
      |> render_change()

    # Narrows with the active search, same as every other figure on
    # the page — not a separate, unfiltered export.
    assert html =~ "group:Recipe Market Flip,i:9304\""
    refute html =~ "i:9999"
  end

  test "an unfiltered result set over the row cap is capped, with a hint to narrow it", %{
    conn: conn
  } do
    # The seeder replaces its catalog atomically (delete_all + re-insert),
    # so this 160-item fixture replaces `setup`'s 2-item one rather than
    # adding to it.
    :ok = RecipeMarketCatalogSeeder.load_from_file!(@bulk_recipe_market_fixture)

    {:ok, view, html} = live(conn, ~p"/recipe-market")

    # 160 items, over the 150-row cap — the table itself renders only
    # 150 <tr>s, and says so, rather than silently dropping the rest
    # with no explanation.
    assert html =~ "150</strong> shown"
    assert html =~ "160</strong> matching"
    assert html =~ "Showing the first 150"
    assert Floki.parse_document!(html) |> Floki.find("table.rf-table tbody tr") |> length() == 150

    # Narrowing below the cap removes both the truncation and its hint.
    html =
      view
      |> form("#filter-form", %{filter: %{search: "Bulk Item 1"}})
      |> render_change()

    refute html =~ "Showing the first 150"
    assert Floki.parse_document!(html) |> Floki.find("table.rf-table tbody tr") |> length() < 150
  end
end
