defmodule WowForeverRecipeFinder.TsmGroupExport do
  @moduledoc """
  TSM4's own plain-text group-import format — verified directly
  against TSM4's own addon Lua source (`ImportExport.lua`'s
  `DecodeGroupExportHelper`, reached via `ProcessImport`'s legacy-path
  decoder), not assumed from memory or vendor docs: a `group:<name>`
  token sets the group path every item token after it lands in, and
  each item is `i:<wowhead_id>`, the whole thing comma-separated —
  `group:MyGroup,i:12345,i:67890`. A comma inside the group name
  itself is escaped as a literal double-backtick (`` `` ``), per the
  same source; no other character was confirmed to need escaping, so
  none else is touched here.

  **Importing this string always creates a brand-new top-level
  group — TSM's own `BulkCreateFromImport` refuses to reuse an
  existing group name, so there is no "import directly into Sell"
  path.** A visitor still drags the freshly-imported group into place
  themselves, same as pasting any other TSM group import string.
  """

  @spec to_import_string(String.t(), [pos_integer()]) :: String.t()
  def to_import_string(group_name, wowhead_ids) do
    item_tokens = wowhead_ids |> Enum.uniq() |> Enum.map(&"i:#{&1}")
    Enum.join(["group:#{escape_group_name(group_name)}" | item_tokens], ",")
  end

  defp escape_group_name(name), do: String.replace(name, ",", "``")
end
