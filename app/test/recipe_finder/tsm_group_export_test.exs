defmodule WowForeverRecipeFinder.TsmGroupExportTest do
  use ExUnit.Case, async: true

  alias WowForeverRecipeFinder.TsmGroupExport

  test "builds a group:<name>,i:<id>,i:<id> string, per TSM4's own verified import format" do
    assert TsmGroupExport.to_import_string("My Group", [12345, 67890]) ==
             "group:My Group,i:12345,i:67890"
  end

  test "deduplicates repeated item ids" do
    assert TsmGroupExport.to_import_string("My Group", [1, 2, 1, 2, 3]) ==
             "group:My Group,i:1,i:2,i:3"
  end

  test "an empty item list still produces a valid (empty) group" do
    assert TsmGroupExport.to_import_string("Empty Group", []) == "group:Empty Group"
  end

  test "escapes a comma in the group name as a literal double-backtick, per TSM's own decoder" do
    assert TsmGroupExport.to_import_string("Flips, Tailoring", [1]) ==
             "group:Flips`` Tailoring,i:1"
  end
end
