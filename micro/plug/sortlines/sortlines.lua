-- Sort the lines spanned by the selection by raw byte order (case-sensitive, so
-- uppercase sorts before lowercase). Whole lines are sorted even if the
-- selection starts or ends mid-line
local config = import("micro/config")
local buffer = import("micro/buffer")
local util = import("micro/util")

function sortlines(bp)
  local buf = bp.Buf
  local cur = buf:GetActiveCursor()

  -- Sort the selection's row span, or the whole file when nothing is selected
  local start_row, stop_row
  if cur:HasSelection() then
    -- Order the endpoints by row since the anchor may sit below the cursor when
    -- selecting upward. Only rows matter here, so a column tiebreak isn't needed:
    -- on a single-row selection the range is one line regardless
    local top = cur.CurSelection[1]
    local bot = cur.CurSelection[2]
    if top.Y > bot.Y then
      top, bot = bot, top
    end
    start_row = top.Y
    stop_row = bot.Y
    -- A selection ending at column 0 of a line (dragged onto the next line) doesn't
    -- include that line, matching VSCode's behavior
    if stop_row > start_row and bot.X == 0 then
      stop_row = stop_row - 1
    end
  else
    start_row = 0
    stop_row = buf:LinesNum() - 1
    -- Skip the empty last line that a trailing newline leaves, which would
    -- otherwise sort to the top
    if stop_row > 0 and util.String(buf:LineBytes(stop_row)) == "" then
      stop_row = stop_row - 1
    end
  end

  -- Collect the full lines in range, tracking the last line's length for Replace.
  -- Count chars since Loc X is a char index, not a byte offset
  local lines = {}
  local last_line_len
  for r = start_row, stop_row do
    local line = util.String(buf:LineBytes(r))
    last_line_len = util.CharacterCountInString(line)
    lines[#lines + 1] = line
  end

  -- Sort by raw byte order so that it's case-sensitive: uppercase (ASCII 65-90)
  -- sorts before lowercase (97-122), e.g. "B" before "a"
  table.sort(lines)

  buf:Replace(buffer.Loc(0, start_row), buffer.Loc(last_line_len, stop_row), table.concat(lines, "\n"))
end

function init()
  config.MakeCommand("sortlines", sortlines, config.NoComplete)
end
