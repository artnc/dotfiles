-- Insert a blank line above the current line, matching its indentation, like
-- VSCode/Sublime's Ctrl+Shift+Enter. Ctrl+Enter (below) uses micro's built-in
-- `Deselect,EndOfLine,InsertNewline` chain instead so that it keeps autoindent
local buffer = import("micro/buffer")
local util = import("micro/util")

function above(bp)
  local cur = bp.Buf:GetActiveCursor()
  cur:ResetSelection()
  local y = cur.Loc.Y
  local indent = util.GetLeadingWhitespace(bp.Buf:Line(y))
  bp.Buf:Insert(buffer.Loc(0, y), indent .. "\n")
  -- Count chars since Loc X is a char index, not a byte offset
  cur:GotoLoc(buffer.Loc(util.CharacterCountInString(indent), y))
  bp:Relocate()
  return true
end
