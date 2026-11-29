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
    RecipeMarketMapPlacement
  }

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
        locations_for: nil
      )
      |> recompute_results()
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
      |> assign(price_snapshot: nil, captured_at: nil, upload_error: nil)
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
        sources: MapSet.new(Map.get(params, "sources", [])),
        min_sold_per_day: parse_float(Map.get(params, "min_sold_per_day")),
        min_price_copper: parse_int(Map.get(params, "min_price_copper"))
      })

    {:noreply, assign(socket, filter: filter)}
  end

  def handle_event("sort_by", %{"field" => field}, socket) do
    field = String.to_existing_atom(field)
    current = socket.assigns.filter

    new_dir = if current.sort_by == field and current.sort_dir == :desc, do: :asc, else: :desc

    {:noreply, assign(socket, filter: %{current | sort_by: field, sort_dir: new_dir})}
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

    {:noreply, assign(socket, locations_for: result)}
  end

  def handle_event("close_locations", _params, socket) do
    {:noreply, assign(socket, locations_for: nil)}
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

  defp known_sources, do: RecipeMarketFilter.known_sources()
  defp source_label(source), do: String.capitalize(source)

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

  # The cheapest known gold price always wins if present; otherwise a
  # known currency/item barter cost (Merchant's Favor named by its own
  # verified wowhead_id — see MerchantFavorFormula's own doc — any
  # other currency/item shown by its raw id, never guessed); otherwise
  # a real "no gold cost" fact for drop/quest sources; otherwise a
  # pending label naming exactly why, per `capture_status` — never a
  # fabricated "free" for something simply not looked up yet.
  defp acquire_cost(market_item) do
    cond do
      market_item.vendor_price_copper ->
        {:price, format_copper(market_item.vendor_price_copper)}

      market_item.vendor_currency_cost != [] ->
        {:text, Enum.map_join(market_item.vendor_currency_cost, ", ", &currency_label/1)}

      market_item.vendor_item_cost != [] ->
        {:text, Enum.map_join(market_item.vendor_item_cost, ", ", &item_cost_label/1)}

      market_item.source == :drop ->
        {:muted, "Loot — no gold cost"}

      market_item.source == :quest ->
        {:muted, "Quest reward — no gold cost"}

      market_item.capture_status == :captured ->
        {:muted, "No seller found"}

      true ->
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
end
