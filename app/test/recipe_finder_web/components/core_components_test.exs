defmodule WowForeverRecipeFinderWeb.CoreComponentsTest do
  @moduledoc """
  `snapshot_freshness/1` is shared by 5 LiveViews (see its own doc) —
  tested once here rather than duplicated five times. Covers the
  server-rendered half only: the UTC fallback text and the
  `phx-hook`/`data-iso` wiring the client-side timezone swap needs
  (see assets/js/app.js's `LocalDatetime` hook) — not the swap
  itself, which has no Elixir side to unit test.
  """
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias WowForeverRecipeFinderWeb.CoreComponents

  test "no snapshot yet" do
    html = render_component(&CoreComponents.snapshot_freshness/1, captured_at: nil)

    assert html =~ "No data uploaded yet"
  end

  test "a captured snapshot renders the UTC fallback and the client-side swap's own wiring" do
    captured_at = ~U[2026-11-30 12:19:00Z]

    html = render_component(&CoreComponents.snapshot_freshness/1, captured_at: captured_at)

    assert html =~ "Snapshot from"
    assert html =~ "2026-11-30 12:19 UTC"
    assert html =~ "saved in this browser"
    assert html =~ ~s(phx-click="clear_snapshot")
    assert html =~ ~s(phx-hook="LocalDatetime")
    assert html =~ ~s(data-iso="2026-11-30T12:19:00Z")
  end
end
