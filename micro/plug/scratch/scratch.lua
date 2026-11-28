-- Persistent scratch buffers that survive editor restarts, like VSCode's
-- untitled tabs. Each scratch buffer is a real file. Contents auto-save
-- (throttled) and on quit, and scratch buffers reopen as tabs on the next launch
local micro = import("micro")
local config = import("micro/config")
local buffer = import("micro/buffer")
local os = import("os")
local filepath = import("path/filepath")

-- Scratch files are namespaced by micro's launch directory so that each
-- directory restores only the buffers created there. The cwd is mirrored as
-- nested subdirs under the root (filepath.Join folds the absolute cwd into path
-- components, and collapses the leading slash), so distinct cwds never collide
local SCRATCH_ROOT = filepath.Join(config.ConfigDir, "scratch")
-- Bind to a local first: os.Getwd also returns an error, which would otherwise
-- expand as a stray extra argument to filepath.Join
local cwd = os.Getwd()
local SCRATCH_DIR = filepath.Join(SCRATCH_ROOT, cwd)
-- Where micro keeps its own crash backups, i.e. the default of its `backupdir`
local BACKUP_DIR = filepath.Join(config.ConfigDir, "backups")
-- Edited scratch buffers are flushed at most this often (2s)
local SAVE_NS = 2000000000
-- True while a flush timer is armed
local savePending = false

local function isScratch(buf)
  return buf.AbsPath ~= "" and filepath.Dir(buf.AbsPath) == SCRATCH_DIR
end

-- The N from an "Untitled-N" name, or nil if the name isn't a scratch name
local function scratchNum(name)
  local digits = name:match("^Untitled%-(%d+)$")
  return digits ~= nil and tonumber(digits) or nil
end

-- A "blank" tab (no file, unmodified, empty) is safe to reuse in place, matching
-- VSCode reusing its empty untitled tab (same rule as the tabs plugin)
local function isBlank(buf)
  return buf.Path == "" and not buf:Modified() and buf:LinesNum() == 1 and buf:Line(0) == ""
end

-- True when a buffer holds no real content: empty, or a lone trailing newline
-- (which micro represents as two empty lines)
local function isEmpty(buf)
  local n = buf:LinesNum()
  return buf:Line(0) == "" and (n == 1 or (n == 2 and buf:Line(1) == ""))
end

-- Scratch tabs show "Untitled-N" and always carry the unsaved "+" of a VSCode
-- untitled tab. micro appends its own "+" only while Buf:Modified(), which the
-- throttled AutoSave clears, so we add the "+" exactly when micro doesn't: a
-- single steady indicator instead of one that flickers off after each save
local function setDisplayName(buf)
  local name = filepath.Base(buf.Path)
  if not buf:Modified() then
    name = name .. " +"
  end
  buf:SetName(name)
end

-- micro names each buffer's crash backup after the buffer's absolute path,
-- escaped the way Go's url.QueryEscape does: unreserved characters kept, space
-- as "+", every other byte as %XX
local function escapePath(path)
  return (path:gsub("[^A-Za-z0-9%-_.~]", function(c)
    return c == " " and "+" or string.format("%%%02X", c:byte())
  end))
end

-- The backup micro keeps for a scratch file, or nil when it would use a name we
-- can't reproduce: util.DetermineEscapePath switches to an md5 hash of the path
-- once the escaped path plus micro's ".micro-backup" temp suffix exceeds the
-- 255-byte filename limit, and prefers a pre-2.0.14 "%"-escaped name if one exists
local function backupPath(path)
  local p = filepath.Join(BACKUP_DIR, escapePath(path))
  return #p + #".micro-backup" <= 255 and p or nil
end

-- Delete a scratch file along with micro's crash backup of it. Without this the
-- backup outlives the discarded content and resurfaces when the Untitled-N
-- number is reused, since micro only clears a backup on a successful save
local function removeScratch(path)
  os.Remove(path)
  local backup = backupPath(path)
  if backup ~= nil then
    os.Remove(backup)
  end
end

-- Apply any leftover crash backup to its scratch file before micro opens it.
-- micro writes these for every modified buffer (every 8s, and again from its
-- panic handler) and deletes them on a successful save, so one surviving here
-- means micro died holding content newer than our last auto-save. micro would
-- handle it by tearing down the screen for a blocking recover/ignore/abort
-- prompt mid-restore, and its "abort" branch returns a pathless empty buffer,
-- which collapses every scratch tab being restored into a single blank tab.
-- For a scratch buffer the answer is always "recover", so do it silently: the
-- rename both applies the backup and clears it, and simply fails when there is
-- no backup, which is the common case
local function recoverBackup(path)
  local backup = backupPath(path)
  if backup ~= nil then
    os.Rename(backup, path)
  end
end

-- Open a scratch file VSCode-style: reuse the current blank tab, else a new tab
local function openScratch(path)
  recoverBackup(path)
  local bp = micro.CurPane()
  if isBlank(bp.Buf) then
    local buf, err = buffer.NewBufferFromFile(path)
    if err ~= nil then
      micro.InfoBar():Error(tostring(err))
      return
    end
    bp:OpenBuffer(buf)
  else
    bp:NewTabCmd({path})
    bp = micro.CurPane()
  end
  setDisplayName(bp.Buf)
end

-- Run fn on every open scratch buffer across all tabs/panes. luar-wrapped Go
-- slices are 1-indexed via __len/__index and don't support ipairs
local function eachScratchBuf(fn)
  local tabs = micro.Tabs().List
  for i = 1, #tabs do
    local panes = tabs[i].Panes
    for j = 1, #panes do
      local buf = panes[j].Buf
      if buf ~= nil and isScratch(buf) then
        fn(buf)
      end
    end
  end
end

-- Recursively delete empty dirs anywhere under SCRATCH_ROOT (post-order), so
-- that a cwd's whole mirror chain vanishes once its last scratch file is gone.
-- Other cwds' (and other running instances') non-empty dirs are skipped:
-- os.Remove only succeeds on an empty dir. The root itself is always kept
local function pruneEmptyDirs(dir)
  dir = dir or SCRATCH_ROOT
  local entries = os.ReadDir(dir)
  if entries ~= nil then
    for i = 1, #entries do
      local entry = entries[i]
      if entry:IsDir() then
        pruneEmptyDirs(filepath.Join(dir, entry:Name()))
      end
    end
  end
  if dir ~= SCRATCH_ROOT then
    os.Remove(dir)
  end
end

-- Flush edited scratch buffers. An emptied scratch is discarded (file removed)
-- so that blank scratch buffers never persist, matching VSCode untitled tabs.
-- Pruning after removals reclaims dirs left empty by this (or another
-- instance's) delete
local function saveScratch()
  local removed = false
  eachScratchBuf(function(buf)
    if isEmpty(buf) then
      removeScratch(buf.AbsPath)
      removed = true
    else
      buf:AutoSave()
      -- AutoSave cleared Modified(), so re-add our own "+" to keep it showing
      setDisplayName(buf)
    end
  end)
  -- A dir can only be emptied by a removal, so skip the tree walk otherwise. This
  -- keeps the 2s throttled auto-save from re-scanning the tree on every keystroke
  if removed then
    pruneEmptyDirs()
  end
end

-- Lowest free Untitled-N, reused VSCode-style: a number is taken if a persisted
-- file uses it or an open scratch buffer does (a brand-new one has no file yet)
local function nextNum()
  local used = {}
  local entries = os.ReadDir(SCRATCH_DIR)
  if entries ~= nil then
    for i = 1, #entries do
      local entry = entries[i]
      if not entry:IsDir() then
        local n = scratchNum(entry:Name())
        if n ~= nil then
          used[n] = true
        end
      end
    end
  end
  eachScratchBuf(function(buf)
    local n = scratchNum(filepath.Base(buf.Path))
    if n ~= nil then
      used[n] = true
    end
  end)
  local n = 1
  while used[n] do
    n = n + 1
  end
  return n
end

local function newscratch(bp)
  openScratch(filepath.Join(SCRATCH_DIR, "Untitled-" .. nextNum()))
end

-- Reopen this directory's scratch buffers in numeric order. No mkdir here: the
-- dir is created lazily on first save (AutoSave + mkparents), so directories
-- without scratch buffers don't litter the scratch root
local function restoreScratch()
  local entries, err = os.ReadDir(SCRATCH_DIR)
  if err ~= nil then
    return
  end
  -- Skip files already open so that re-running on a config reload (which
  -- re-invokes init) doesn't duplicate tabs: NewBufferFromFile dedups the
  -- buffer, but NewTabCmd still adds a second tab pointing at it
  local open = {}
  eachScratchBuf(function(buf)
    open[buf.AbsPath] = true
  end)
  -- Entries also include child mirror-dirs of deeper cwds. Keep only this dir's
  -- own Untitled-N files
  local nums = {}
  for i = 1, #entries do
    local entry = entries[i]
    local n = not entry:IsDir() and scratchNum(entry:Name())
    if n then
      nums[#nums + 1] = n
    end
  end
  table.sort(nums)
  for _, n in ipairs(nums) do
    local path = filepath.Join(SCRATCH_DIR, "Untitled-" .. n)
    if not open[path] then
      openScratch(path)
    end
  end
end

-- Throttled auto-save: the first edit to a scratch buffer arms a 2s timer that
-- flushes every scratch buffer. Deliberately a throttle and not a debounce:
-- rearming on each keystroke starves the save for as long as typing continues,
-- so a long uninterrupted burst would never reach disk and a crash mid-burst
-- would leave nothing for restoreScratch to reopen
function onAnyEvent()
  local bp = micro.CurPane()
  if bp == nil or bp.Buf == nil or not isScratch(bp.Buf) or not bp.Buf:Modified() then
    return
  end
  -- micro shows its own "+" once modified. Drop ours so that it isn't doubled
  setDisplayName(bp.Buf)
  if savePending then
    return
  end
  savePending = true
  micro.After(SAVE_NS, function()
    savePending = false
    saveScratch()
  end)
end

-- Flush before a single tab close (preQuit) or a full quit (preQuitAll).
-- saveScratch prunes any dir its removals leave empty
function preQuit(bp)
  saveScratch()
  return true
end

preQuitAll = preQuit

-- Prompt Save As for a scratch pane (VSCode untitled behavior). On success drop
-- the hidden backing file (and any dir it empties) and clear the Untitled name
-- so that it becomes an ordinary file. `andThen` runs after, to chain prompts
-- in Save All
local function promoteScratch(pane, andThen)
  local oldPath = pane.Buf.AbsPath
  pane:SaveAsCB("Save", function()
    removeScratch(oldPath)
    pruneEmptyDirs()
    pane.Buf:SetName("")
    if andThen ~= nil then
      andThen()
    end
  end)
end

-- Discard a scratch pane: drop the hidden file, reclaim any dir it empties, then
-- run onClose to perform the actual close
local function discardScratch(bp, onClose)
  removeScratch(bp.Buf.AbsPath)
  pruneEmptyDirs()
  if onClose ~= nil then
    onClose()
  end
end

-- Prompt to save a scratch buffer before its tab closes, VSCode untitled style.
-- Returns false when bp isn't a scratch pane, so the caller closes it normally.
-- For a scratch pane it shows an async Y/N prompt and returns true: "no" discards
-- the hidden file, "yes" saves to a real path (promoting it out of scratch so
-- that the hidden file is no longer used), "esc" leaves the tab open. onClose
-- runs after a save or discard, to perform the actual close
function promptClose(bp, onClose)
  if not isScratch(bp.Buf) then
    return false
  end
  -- An empty scratch (no real content) needs no save prompt, so just discard it
  if isEmpty(bp.Buf) then
    discardScratch(bp, onClose)
    return true
  end
  micro.InfoBar():YNPrompt('Save "' .. filepath.Base(bp.Buf.Path) .. '" before closing? (y,n,esc)', function(yes, canceled)
    if canceled then
      return
    elseif yes then
      promoteScratch(bp, onClose)
    else
      discardScratch(bp, onClose)
    end
  end)
  return true
end

-- A manual save (Ctrl-S) of a scratch buffer must not write the hidden scratch
-- file. Returning false cancels that default, and promoteScratch prompts for a
-- real path instead. Our throttled persistence uses Buffer:AutoSave, not this
-- action, so it isn't intercepted
function preSave(bp)
  if not isScratch(bp.Buf) then
    return true
  end
  promoteScratch(bp)
  return false
end

-- Save All: VSCode prompts Save As for each untitled. Save real files directly,
-- then chain a Save-As prompt per scratch buffer (the InfoBar shows one prompt
-- at a time). Cancel the native Save All so that scratch buffers aren't dumped
-- to their hidden path
function preSaveAll(bp)
  local scratchPanes = {}
  local seen = {}
  local tabs = micro.Tabs().List
  for i = 1, #tabs do
    local panes = tabs[i].Panes
    for j = 1, #panes do
      local pane = panes[j]
      local buf = pane.Buf
      if buf ~= nil and isScratch(buf) and not seen[buf.AbsPath] then
        seen[buf.AbsPath] = true
        scratchPanes[#scratchPanes + 1] = pane
      elseif buf ~= nil and buf.Path ~= "" and buf:Modified() then
        buf:Save()
      end
    end
  end
  local function promptNext(k)
    if k <= #scratchPanes then
      promoteScratch(scratchPanes[k], function()
        promptNext(k + 1)
      end)
    end
  end
  promptNext(1)
  return false
end

function init()
  config.MakeCommand("newscratch", newscratch, config.NoComplete)
  -- Restore only on the real launch, not on a config reload (which re-runs init
  -- and would reopen closed-but-persisted scratch files). `restored` is an
  -- implicit module global, not a local: a reload re-executes this whole chunk
  -- (resetting locals) but reuses the module table, so the global survives. No
  -- top-level `restored = false` exists, so re-execution never clears it
  if not restored then
    restored = true
    -- Restore only on a bare launch, where the startup buffer is blank. When
    -- micro is opened to edit a specific file (e.g. git's COMMIT_EDITMSG, or
    -- `micro foo`), that file is already loaded here, so don't also reopen this
    -- cwd's scratch tabs alongside it
    local bp = micro.CurPane()
    if bp ~= nil and bp.Buf ~= nil and isBlank(bp.Buf) then
      restoreScratch()
    end
  end
end
