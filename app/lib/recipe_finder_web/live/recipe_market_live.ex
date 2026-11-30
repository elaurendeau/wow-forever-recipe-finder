defmodule WowForeverRecipeFinderWeb.RecipeMarketLive do
  @moduledoc """
  Per docs/PRD.md § 7.14: browse every recipe/pattern item this app
  has real acquisition data for, see its current AH price under the
  shared price basis, and where to actually get it. Shares its
  uploaded TSM snapshot with every other page via the same
  client-held `localStorage` keys (see assets/js/app.js's
  `TsmSnapshot` hook).

  Per docs/CODE_STYLE.md's Humble Object rule, this module only calls
  context functions (`RecipeMarket`, `RecipeMarketFilter`,
  `RecipeMarketMapPlacement`, `ProfitComputation.parse_export/1`) and
  assigns their results — the actual join/filter/placement logic all
  lives there, not here.
  """

  use WowForeverRecipeFinderWeb, :live_view

  alias WowForeverRecipeFinder.{
    PriceSnapshot,
    ProfitComputation,
    RecipeMarket,
    RecipeMarketFilter,
    RecipeMarketItem,
    RecipeMarketMapPlacement
  }

  # The whole populated canvas minus Wowhead's dead left margin — same
  # constant as WritsLive's own, see docs/DATA_SOURCES.md § Wowhead
  # WoW Forever World Map.
  @full_view_box "8192 0 36352 37888"

  @impl true
  def mount(_params, _session, socket) do
    {world_map, _map_load_error} =
      case RecipeMarketMapPlacement.load_world_map() do
        {:ok, world_map} -> {world_map, nil}
        {:error, reason} -> {nil, reason}
      end

    socket =
      socket
      |> assign(
        price_snapshot: nil,
        captured_at: nil,
        upload_error: nil,
        filter: RecipeMarketFilter.default_criteria(),
        price_basis: ProfitComputation.default_price_basis(),
        world_map: world_map,
        locations_for: nil,
        # Route-building selection, mirroring WritsLive's own — an
        # ordered list (not a MapSet), since the order is the source
        # of the number shown next to each checked row, deliberately
        # session-only (not persisted like the uploaded snapshot).
        selected_item_ids: [],
        map_open?: false,
        selected_pin_id: nil,
        # The Method column's own Excel-style filter dropdown — see
        # RecipeMarketFilter's moduledoc for why Method is the only
        # acquisition filter now (Source used to be a second, ANDed
        # one, which was confusing in practice).
        method_filter_open?: false,
        zone_filter_open?: false,
        stock_filter_open?: false,
        faction_filter_open?: false
      )
      |> recompute_results()
      |> ensure_zones_initialized()
      |> allow_upload(:tsm_export, accept: ~w(.lua), max_entries: 1, max_file_size: 20_000_000)

    {:ok, socket}
  end

  @impl true
  def handle_event("validate_upload", _params, socket), do: {:noreply, socket}

  def handle_event("process_upload", _params, socket) do
    case consume_uploaded_entries(socket, :tsm_export, fn %{path: path}, _entry ->
           {:ok, File.read!(path)}
         end) do
      [export_text] ->
        captured_at = DateTime.utc_now()

        case load_export(socket, export_text, captured_at, nil) do
          {:ok, socket} ->
            {:noreply,
             push_event(socket, "store_snapshot", %{
               data: export_text,
               captured_at: DateTime.to_iso8601(captured_at)
             })}

          {:error, socket} ->
            {:noreply, socket}
        end

      [] ->
        {:noreply, assign(socket, upload_error: "No file was uploaded.")}
    end
  end

  def handle_event("restore_snapshot", %{"data" => export_text} = params, socket) do
    captured_at =
      case DateTime.from_iso8601(params["captured_at"] || "") do
        {:ok, dt, _offset} -> dt
        {:error, _reason} -> DateTime.utc_now()
      end

    case load_export(socket, export_text, captured_at, params["realm"]) do
      {:ok, socket} -> {:noreply, socket}
      {:error, socket} -> {:noreply, push_event(socket, "clear_snapshot", %{})}
    end
  end

  def handle_event("clear_snapshot", _params, socket) do
    socket =
      socket
      |> assign(
        price_snapshot: nil,
        captured_at: nil,
        upload_error: nil,
        selected_item_ids: [],
        map_open?: false,
        selected_pin_id: nil
      )
      |> recompute_results()
      |> push_event("clear_snapshot", %{})

    {:noreply, socket}
  end

  def handle_event("select_realm", %{"realm" => realm}, socket) do
    snapshot = PriceSnapshot.for_realm(socket.assigns.price_snapshot, realm)

    socket =
      socket
      |> assign(price_snapshot: snapshot)
      |> recompute_results()
      |> push_event("store_realm", %{realm: realm})

    {:noreply, socket}
  end

  def handle_event("set_price_basis", %{"basis" => basis}, socket) do
    {:noreply,
     socket |> assign(price_basis: String.to_existing_atom(basis)) |> recompute_results()}
  end

  def handle_event("filter_changed", %{"filter" => params}, socket) do
    filter =
      socket.assigns.filter
      |> Map.merge(%{
        search: Map.get(params, "search", socket.assigns.filter.search),
        acquire_methods: MapSet.new(Map.get(params, "acquire_methods", [])),
        zones: MapSet.new(Enum.map(Map.get(params, "zones", []), &String.to_integer/1)),
        stock_statuses: MapSet.new(Map.get(params, "stock_statuses", [])),
        factions: MapSet.new(Map.get(params, "factions", [])),
        min_sold_per_day: parse_float(Map.get(params, "min_sold_per_day")),
        min_price_copper: parse_int(Map.get(params, "min_price_copper")),
        max_cost_copper: parse_int(Map.get(params, "max_cost_copper"))
      })

    {:noreply, persist_filter(socket, filter)}
  end

  def handle_event("sort_by", %{"field" => field}, socket) do
    field = String.to_existing_atom(field)
    current = socket.assigns.filter

    new_dir = if current.sort_by == field and current.sort_dir == :desc, do: :asc, else: :desc

    {:noreply, persist_filter(socket, %{current | sort_by: field, sort_dir: new_dir})}
  end

  # Restores a visitor's filter/sort choices from their own browser
  # storage (see assets/js/app.js's `FilterPersistence` hook) — the
  # visitor asked for this directly, after rebuilding the Method
  # filter from scratch more than once and not wanting it to keep
  # resetting. Never trusts the stored JSON blindly —
  # `RecipeMarketFilter.from_storable/1` validates every field itself,
  # falling back to `default_criteria/0` for anything it doesn't
  # recognize (e.g. storage from a future version of this page with
  # fields this one doesn't know about).
  def handle_event("restore_filter", %{"filter" => json}, socket) do
    filter =
      case Jason.decode(json) do
        {:ok, stored} -> RecipeMarketFilter.from_storable(stored)
        {:error, _reason} -> socket.assigns.filter
      end

    {:noreply, socket |> assign(filter: filter) |> ensure_zones_initialized()}
  end

  # Opens the per-item "where to get it" popup — the visitor's own
  # request: click a recipe item, see every known NPC/zone/`/way`
  # waypoint for it, since this app has no interactive map rendering
  # for the recipe market yet (see docs/PRD.md § 7.14's own scope
  # note) — the real location data is still fully usable as a copyable
  # in-game waypoint, same convention as the Writs map's own
  # `/way`-command copy button.
  def handle_event("show_locations", %{"wowhead_id" => wowhead_id_str}, socket) do
    wowhead_id = String.to_integer(wowhead_id_str)
    result = Enum.find(socket.assigns.results, &(&1.market_item.wowhead_id == wowhead_id))

    # Only one floating panel at a time, same rule as the map's own
    # toggle below — otherwise they can stack and cover each other.
    {:noreply, assign(socket, locations_for: result, map_open?: false)}
  end

  def handle_event("close_locations", _params, socket) do
    {:noreply, assign(socket, locations_for: nil)}
  end

  # Builds the route selection — checking an item's row adds every one
  # of its known pins to the map (an item can have several locations,
  # unlike a writ's single hand-in). Mirrors WritsLive's own
  # `toggle_writ_selection`, including the append-not-prepend order
  # (first checked = #1, same as `selection_number/2` below).
  def handle_event("toggle_item_selection", %{"id" => id_str}, socket) do
    id = String.to_integer(id_str)
    selected = socket.assigns.selected_item_ids

    selected = if id in selected, do: List.delete(selected, id), else: selected ++ [id]

    {:noreply, assign(socket, selected_item_ids: selected)}
  end

  def handle_event("clear_selection", _params, socket) do
    {:noreply, assign(socket, selected_item_ids: [])}
  end

  def handle_event("toggle_map_panel", _params, socket) do
    open? = not socket.assigns.map_open?

    socket =
      assign(socket,
        map_open?: open?,
        locations_for: if(open?, do: nil, else: socket.assigns.locations_for)
      )

    {:noreply, socket}
  end

  def handle_event("select_pin", %{"id" => id}, socket) do
    {:noreply, assign(socket, selected_pin_id: id)}
  end

  def handle_event("clear_pin", _params, socket) do
    {:noreply, assign(socket, selected_pin_id: nil)}
  end

  # The Method column header's own click-to-filter dropdown — see
  # RecipeMarketFilter's moduledoc for why this replaced the old
  # separate Source checkbox row instead of living alongside it.
  def handle_event("toggle_method_filter", _params, socket) do
    {:noreply, assign(socket, method_filter_open?: not socket.assigns.method_filter_open?)}
  end

  def handle_event("select_all_methods", _params, socket) do
    filter = %{socket.assigns.filter | acquire_methods: MapSet.new(known_acquire_methods())}
    {:noreply, persist_filter(socket, filter)}
  end

  def handle_event("clear_all_methods", _params, socket) do
    filter = %{socket.assigns.filter | acquire_methods: MapSet.new()}
    {:noreply, persist_filter(socket, filter)}
  end

  # The Zone column's own Excel-style filter dropdown — same mechanism
  # as Method's, just over a data-dependent list (every zone the
  # current catalog actually has a location in) instead of a small
  # fixed enum.
  def handle_event("toggle_zone_filter", _params, socket) do
    {:noreply, assign(socket, zone_filter_open?: not socket.assigns.zone_filter_open?)}
  end

  def handle_event("select_all_zones", _params, socket) do
    filter = %{socket.assigns.filter | zones: MapSet.new(known_zone_ids(socket))}
    {:noreply, persist_filter(socket, filter)}
  end

  def handle_event("clear_all_zones", _params, socket) do
    filter = %{socket.assigns.filter | zones: MapSet.new()}
    {:noreply, persist_filter(socket, filter)}
  end

  def handle_event("toggle_stock_filter", _params, socket) do
    {:noreply, assign(socket, stock_filter_open?: not socket.assigns.stock_filter_open?)}
  end

  def handle_event("select_all_stock", _params, socket) do
    filter = %{socket.assigns.filter | stock_statuses: MapSet.new(known_stock_statuses())}
    {:noreply, persist_filter(socket, filter)}
  end

  def handle_event("clear_all_stock", _params, socket) do
    filter = %{socket.assigns.filter | stock_statuses: MapSet.new()}
    {:noreply, persist_filter(socket, filter)}
  end

  # The Faction column's own Excel-style filter dropdown — the
  # visitor directly asked "I want to know the vendor is accessible by
  # which faction," then confirmed they wanted it as a real filter,
  # same pattern as Method/Zone/Limited.
  def handle_event("toggle_faction_filter", _params, socket) do
    {:noreply, assign(socket, faction_filter_open?: not socket.assigns.faction_filter_open?)}
  end

  def handle_event("select_all_factions", _params, socket) do
    filter = %{socket.assigns.filter | factions: MapSet.new(known_factions())}
    {:noreply, persist_filter(socket, filter)}
  end

  def handle_event("clear_all_factions", _params, socket) do
    filter = %{socket.assigns.filter | factions: MapSet.new()}
    {:noreply, persist_filter(socket, filter)}
  end

  # The "Clear all filters" button on the active-filters banner — the
  # visitor asked for the banner itself after being confused by a
  # silently-narrowed filter (restored from their own browser storage)
  # making the table look broken/empty with no visible explanation.
  # Resets every dimension at once, same default-criteria shape as a
  # brand-new visitor would start from.
  def handle_event("clear_all_filters", _params, socket) do
    socket =
      socket
      |> assign(filter: RecipeMarketFilter.default_criteria())
      |> ensure_zones_initialized()

    {:noreply, persist_filter(socket, socket.assigns.filter)}
  end

  defp load_export(socket, export_text, captured_at, saved_realm) do
    case ProfitComputation.parse_export(export_text) do
      {:ok, snapshot} ->
        snapshot = PriceSnapshot.for_realm(snapshot, saved_realm)

        socket =
          socket
          |> assign(price_snapshot: snapshot, captured_at: captured_at, upload_error: nil)
          |> recompute_results()

        {:ok, socket}

      {:error, reason} ->
        {:error, assign(socket, upload_error: format_parse_error(reason))}
    end
  end

  # Acquisition data (vendor price, source, locations) doesn't depend
  # on an uploaded snapshot at all — only the AH-side figures
  # (Sold/day, Confidence, Price) do. An empty snapshot (no prices
  # known for anything) lets the table render fully, with those
  # columns correctly showing "—", before any upload — never an
  # artificial empty state for data that's already real.
  @empty_snapshot %PriceSnapshot{prices_by_item_id: %{}}

  defp recompute_results(socket) do
    socket = assign(socket, locations_for: nil)
    snapshot = socket.assigns.price_snapshot || @empty_snapshot

    assign(socket, results: RecipeMarket.compute_results(snapshot, socket.assigns.price_basis))
  end

  # Assigns the new filter and pushes it to the visitor's own browser
  # storage in the same step, so every filter-mutating handler stays
  # persisted without having to remember to do both — see
  # `handle_event("restore_filter", ...)` above and
  # `RecipeMarketFilter.to_storable/1`.
  defp persist_filter(socket, filter) do
    socket
    |> assign(filter: filter)
    |> push_event("store_filter", %{filter: Jason.encode!(RecipeMarketFilter.to_storable(filter))})
  end

  # `filter.zones` starts `nil` (RecipeMarketFilter's own "no
  # restriction, dataset unknown" default — there's no static
  # `@known_zones` the way there is for Method). The first time results
  # are available (mount, or a restored filter that itself had zones
  # untouched), fill it in with every zone the current catalog actually
  # has, so it behaves as a concrete, checkable set from then on —
  # `nil` would otherwise need special-casing in every place that
  # renders/toggles individual zone checkboxes.
  defp ensure_zones_initialized(socket) do
    if is_nil(socket.assigns.filter.zones) do
      filter = %{socket.assigns.filter | zones: MapSet.new(known_zone_ids(socket))}
      assign(socket, filter: filter)
    else
      socket
    end
  end

  defp known_zone_ids(socket) do
    socket
    |> known_zones()
    |> Enum.map(fn {id, _label} -> id end)
  end

  defp known_zones(socket), do: known_zones(socket.assigns.results, socket.assigns.world_map)
  defp known_zones(_results, nil), do: []

  defp known_zones(results, world_map),
    do: RecipeMarketMapPlacement.known_zones(results, world_map)

  # The active-filters banner's own data — see
  # `RecipeMarketFilter.active_filters/2`'s own doc for why this is a
  # context call plus a display-formatting step, not business logic
  # inlined here.
  defp active_filters(filter, results, world_map) do
    known_zone_ids = known_zones(results, world_map) |> Enum.map(fn {id, _label} -> id end)
    RecipeMarketFilter.active_filters(filter, known_zone_ids)
  end

  defp active_filter_label({:search, term}), do: ~s(Search "#{term}")
  defp active_filter_label({:acquire_methods, n, total}), do: "Method #{n}/#{total}"
  defp active_filter_label({:zones, n, total}), do: "Zone #{n}/#{total}"
  defp active_filter_label({:stock_statuses, n, total}), do: "Limited #{n}/#{total}"
  defp active_filter_label({:factions, n, total}), do: "Faction #{n}/#{total}"
  defp active_filter_label({:min_sold_per_day, v}), do: "Min sold/day #{format_number(v)}"
  defp active_filter_label({:min_price_copper, v}), do: "Min sell #{format_copper(v)}"
  defp active_filter_label({:max_cost_copper, v}), do: "Max buy #{format_copper(v)}"

  defp parse_float(nil), do: nil
  defp parse_float(""), do: nil

  defp parse_float(str) do
    case Float.parse(str) do
      {value, _} -> value
      :error -> nil
    end
  end

  defp parse_int(nil), do: nil
  defp parse_int(""), do: nil

  defp parse_int(str) do
    case Integer.parse(str) do
      {value, _} -> value
      :error -> nil
    end
  end

  defp format_parse_error({:no_load_data_lines_found}),
    do: "That doesn't look like a TSM AppData.lua export — no price tables were found in it."

  defp format_parse_error({:table_not_found, table}),
    do: "This export has no #{table} table — it may be from an unsupported TSM version."

  defp format_parse_error({:no_usable_rows, table}),
    do:
      "This export's #{table} table has no price data yet — try running a fresh AH scan in TSM first."

  defp format_parse_error(_other), do: "Couldn't read this file as a TSM export."

  defp known_acquire_methods, do: RecipeMarketFilter.known_acquire_methods()
  defp known_stock_statuses, do: RecipeMarketFilter.known_stock_statuses()
  defp known_factions, do: RecipeMarketFilter.known_factions()

  defp method_checkbox_label("gold"), do: "Gold"
  defp method_checkbox_label("currency"), do: "Currency"
  defp method_checkbox_label("item"), do: "Item"
  defp method_checkbox_label("drop"), do: "Drop"
  defp method_checkbox_label("quest"), do: "Quest"
  defp method_checkbox_label("pending"), do: "Pending"

  defp stock_status_label("limited"), do: "Limited"
  defp stock_status_label("unlimited"), do: "Unlimited"
  defp stock_status_label("unknown"), do: "Unknown"

  defp stock_status_cell(market_item) do
    case RecipeMarketItem.stock_status(market_item) do
      :limited -> {:known, "Limited"}
      :unlimited -> {:muted, "Unlimited"}
      :unknown -> {:muted, "—"}
    end
  end

  defp faction_label("alliance"), do: "Alliance"
  defp faction_label("horde"), do: "Horde"
  defp faction_label("unknown"), do: "Unknown"

  # Every faction this item is known accessible by, as a comma-joined
  # label — "Alliance, Horde" for an item sold both ways, "Unknown"
  # (muted, same treatment as any other "we don't know" cell on this
  # page) when `RecipeMarketItem.factions/1` found no recorded faction
  # on any of its locations.
  defp faction_cell(market_item) do
    case RecipeMarketItem.factions(market_item) do
      [:unknown] ->
        {:muted, "Unknown"}

      factions ->
        {:known, factions |> Enum.map(&(&1 |> to_string() |> faction_label())) |> Enum.join(", ")}
    end
  end

  # LiveView's connected-mount diff for the unfiltered 1,502-row table
  # takes several seconds for the client to apply (confirmed via
  # Playwright against production: clicks landing before it finishes
  # are silently dropped, since the view isn't done patching yet) —
  # a real cost of rendering every row at once, not a bug in any one
  # row. Capped here instead of solved with pagination controls, since
  # the search/source/threshold filters already exist for narrowing
  # down to a manageable set; this just stops the *default*, totally
  # unfiltered view from being the slow case.
  @page_size 150
  defp page_size, do: @page_size

  defp wowhead_url(wowhead_id), do: "https://www.wowhead.com/forever/item=#{wowhead_id}"

  defp teaches_label([]), do: "—"

  defp teaches_label(patterns) do
    patterns
    |> Enum.map(&"#{&1.name} (#{profession_label(&1.profession_slug)}, skill #{&1.skill})")
    |> Enum.join(", ")
  end

  defp profession_label(slug), do: slug |> String.capitalize()

  # The Acquire column used to be one cell mixing two different
  # questions — "how" (gold/currency/item/drop/quest/pending) and
  # "how much" — which left no single numeric field to filter/sort the
  # Cost column by. Split in two: `acquire_method_label/1` is the
  # coarse "how" (also `RecipeMarketItem.acquire_method/1`'s own filter
  # category — Drop and Quest kept as separate buckets, not merged
  # into one "Free," since farming a mob and completing a quest are
  # different things to go do), `acquire_cost_cell/1` is the specific
  # value/detail — never collapsing the fine-grained `capture_status`
  # reasons the old single cell already distinguished.
  defp acquire_method_label(market_item) do
    case RecipeMarketItem.acquire_method(market_item) do
      :gold -> "Gold"
      :currency -> "Currency"
      :item -> "Item"
      :drop -> "Drop"
      :quest -> "Quest"
      :pending -> "Pending"
    end
  end

  defp acquire_method_tooltip(market_item) do
    case RecipeMarketItem.acquire_method(market_item) do
      :gold ->
        "Buy it for gold at a vendor."

      :currency ->
        "Buy it with a non-gold currency (e.g. Merchant's Favor) at a vendor."

      :item ->
        "Buy it by bartering another item at a vendor."

      :drop ->
        "No gold cost — loot from a mob."

      :quest ->
        "No gold cost — a quest reward."

      :pending ->
        "Not yet known how to acquire this — #{capture_status_label(market_item.capture_status)}."
    end
  end

  defp acquire_cost_cell(market_item) do
    case RecipeMarketItem.acquire_method(market_item) do
      :gold ->
        {:price, format_copper(market_item.vendor_price_copper)}

      :currency ->
        {:text, Enum.map_join(market_item.vendor_currency_cost, ", ", &currency_label/1)}

      :item ->
        {:text, Enum.map_join(market_item.vendor_item_cost, ", ", &item_cost_label/1)}

      :drop ->
        {:muted, "No gold cost (loot)"}

      :quest ->
        {:muted, "No gold cost (quest)"}

      :pending ->
        {:pending, capture_status_label(market_item.capture_status)}
    end
  end

  # Merchant's Favor (wowhead_id 3402) is the one currency this app
  # already has a verified name for — see MerchantFavorFormula's own
  # doc. Any other currency id is shown as-is, never guessed.
  defp currency_label(%{currency_id: 3402, amount: amount}), do: "#{amount}x Merchant's Favor"
  defp currency_label(%{currency_id: id, amount: amount}), do: "#{amount}x currency ##{id}"
  defp item_cost_label(%{item_id: id, amount: amount}), do: "#{amount}x item ##{id}"

  defp capture_status_label(:skipped_drop), do: "Loot — not looked up"
  defp capture_status_label(:skipped_unknown_source), do: "Source unknown"
  defp capture_status_label(:no_seller_on_wowhead), do: "No seller found"
  defp capture_status_label(:no_source_on_wowhead), do: "Not found on Wowhead"
  defp capture_status_label(_other), do: "Not captured yet"

  defp format_copper(nil), do: "—"

  defp format_copper(copper) do
    copper = round(copper)
    neg = copper < 0
    copper = abs(copper)
    gold = div(copper, 10_000)
    silver = div(rem(copper, 10_000), 100)
    cop = rem(copper, 100)

    parts =
      [{gold, "g"}, {silver, "s"}, {cop, "c"}]
      |> Enum.drop_while(fn {v, unit} -> v == 0 and unit != "c" end)
      |> Enum.map(fn {v, unit} -> "#{v}#{unit}" end)
      |> Enum.join(" ")

    if neg, do: "-" <> parts, else: parts
  end

  defp format_number(nil), do: "—"
  defp format_number(n) when is_float(n), do: :erlang.float_to_binary(n, decimals: 3)
  defp format_number(n), do: Integer.to_string(n)

  defp format_pct(nil), do: "—"
  defp format_pct(n), do: "#{:erlang.float_to_binary(n * 1.0, decimals: 0)}%"

  defp sort_indicator(filter, field) do
    cond do
      filter.sort_by != field -> ""
      filter.sort_dir == :desc -> " ▼"
      true -> " ▲"
    end
  end

  defp th_class(filter, field) do
    if filter.sort_by == field, do: "num sorted", else: "num"
  end

  defp waypoint_command(zone_name, location) do
    "/way #{zone_name} #{format_coord(location.way_x)} #{format_coord(location.way_y)}"
  end

  defp format_coord(value) when is_float(value) and value == trunc(value),
    do: Integer.to_string(trunc(value))

  defp format_coord(value), do: :erlang.float_to_binary(value * 1.0, [:compact, decimals: 1])

  defp zone_name(zone_id, world_map), do: RecipeMarketMapPlacement.zone_name(zone_id, world_map)

  # Every zone name an item's own locations resolve to, comma-joined —
  # an item can have several (different sellers/drop mobs in
  # different zones). "—" for an item with no known location at all,
  # never a blank cell with no explanation.
  defp zone_cell(_market_item, nil), do: "—"

  defp zone_cell(market_item, world_map) do
    case RecipeMarketItem.zone_ids(market_item) do
      [] ->
        "—"

      ids ->
        ids
        |> Enum.map(&(zone_name(&1, world_map) || "Zone ##{&1}"))
        |> Enum.sort()
        |> Enum.join(", ")
    end
  end

  # Everything below here is the interactive map — SVG path/view-box
  # formatting and pin/panel lookups, all pure view-formatting per
  # docs/CODE_STYLE.md's Humble Object rule, mirroring WritsLive's own
  # map helpers (see its own doc for why these live here and not in a
  # context module: no business logic, just drawing).

  defp full_view_box, do: @full_view_box

  defp rect_view_box({{x1, y1}, {x2, y2}}), do: "#{x1} #{y1} #{x2 - x1} #{y2 - y1}"

  defp continent_label("kalimdor"), do: "Kalimdor"
  defp continent_label("eastern-kingdoms"), do: "Eastern Kingdoms"
  defp continent_label("zephras-isle"), do: "Zephras Isle"
  defp continent_label(key), do: String.capitalize(key)

  defp svg_path(polygons) do
    Enum.map_join(polygons, " ", fn rings -> Enum.map_join(rings, " ", &ring_path/1) end)
  end

  defp ring_path([]), do: ""

  defp ring_path([{x0, y0} | rest]) do
    "M#{fmt_coord(x0)} #{fmt_coord(y0)}" <>
      Enum.map_join(rest, "", fn {x, y} -> " L#{fmt_coord(x)} #{fmt_coord(y)}" end) <> " Z"
  end

  defp fmt_coord(n) when is_integer(n), do: Integer.to_string(n)
  defp fmt_coord(n), do: :erlang.float_to_binary(n * 1.0, decimals: 1)

  defp pin_title(%{npc_name: nil}), do: "Unknown NPC"
  defp pin_title(%{npc_name: name}), do: name

  # The pin currently open in the side panel, or nil — looked up by id
  # each render rather than carried as a full pin in the socket so a
  # filter change that drops a pin's last item also drops the panel.
  defp selected_pin(_pins, nil), do: nil
  defp selected_pin(pins, id), do: Enum.find(pins, &(&1.id == id))

  # The little number shown next to a checked row's checkbox — nil
  # (not rendered) for an item that isn't selected at all. Same rule
  # as WritsLive's own `selection_number/2`.
  defp selection_number(selected_item_ids, wowhead_id) do
    case Enum.find_index(selected_item_ids, &(&1 == wowhead_id)) do
      nil -> nil
      index -> index + 1
    end
  end
end
