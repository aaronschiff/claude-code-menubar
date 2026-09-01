-- Claude Code session indicator for the macOS menubar.
--
-- Reads the per-PID session files that Claude Code already maintains in
-- ~/.claude/sessions/<pid>.json and shows the Claude Code mascot, tinted to
-- the most urgent session state. No Claude Code hooks required.
--
--   white  working   (status "busy")
--   green  ready     (status "idle"    — turn finished, waiting on you)
--   amber  needs you (status "waiting" — permission prompt or question)
--   grey   idle      (no sessions running)
--
-- Troubleshoot from a terminal with:
--   hs -c 'print(require("claude-menubar").status())'

local M = {}

local HOME = os.getenv("HOME")
local SESSIONS_DIR = HOME .. "/.claude/sessions"

-- Colours chosen to stay legible against both light and dark menubars.
local COLORS = {
  busy    = { hex = "#FFFFFF" },
  idle    = { hex = "#5CB37A" },
  waiting = { hex = "#FFB020" },
  none    = { hex = "#8A94A6", alpha = 0.45 },
  eye     = { hex = "#1A1A1A" },
}

local LABEL = { busy = "working", idle = "ready", waiting = "needs you" }
local RANK  = { waiting = 1, idle = 2, busy = 3 }

-- The Claude Code mascot, transcribed from the CLI's startup banner. The art is
-- 16x5 *terminal cells*, and a cell is twice as tall as it is wide, so each cell
-- is drawn as a 1:2 rectangle to preserve the original proportions.
--   "#" body   "O" eye   "." transparent
local ART = {
  "..############..",
  "..##O######O##..",
  "################",
  "..############..",
  "....#.#..#.#....",
}

-- Cell width in POINTS. The canvas is sized in points and imageFromCanvas
-- returns a 2x (retina) raster, so a cell is 2 * ICON_CELL_PT device pixels.
-- Keep that a whole number or cell edges land mid-pixel and the body picks up
-- faint seams — which limits the crisp sizes to 16x10, 24x15 and 32x20 points.
local ICON_CELL_PT = 1.5                                   -- => 24 x 15 points
local ICON_W, ICON_H = 16 * ICON_CELL_PT, 10 * ICON_CELL_PT

local REAP_SECONDS = 3   -- backstop for sessions that died without cleanup

local menubar_item = nil
local watcher = nil
local reap_timer = nil
local icon_cache = {}

-- ── Icon ────────────────────────────────────────────────────────────────────
local function build_icon(status)
  local body = COLORS[status] or COLORS.busy
  local c = ICON_CELL_PT
  local canvas = hs.canvas.new({ x = 0, y = 0, w = ICON_W, h = ICON_H })

  local n = 0
  for row = 1, #ART do
    for col = 1, #ART[row] do
      local cell = ART[row]:sub(col, col)
      if cell ~= "." then
        n = n + 1
        canvas[n] = {
          type = "rectangle",
          action = "fill",
          fillColor = (cell == "O") and COLORS.eye or body,
          -- Cells are 1:2, matching the terminal character cells of the original.
          frame = {
            x = (col - 1) * c, y = (row - 1) * 2 * c,
            w = c, h = 2 * c,
          },
        }
      end
    end
  end

  local image = canvas:imageFromCanvas()
  canvas:delete()
  -- Pin the display size: the raster is 2x these points, so it lands exactly
  -- on device pixels rather than being resampled.
  return image:setSize({ w = ICON_W, h = ICON_H })
end

local function icon_for(status)
  if not icon_cache[status] then icon_cache[status] = build_icon(status) end
  return icon_cache[status]
end

-- ── Reading session state ───────────────────────────────────────────────────
local function read_session_files()
  local out = {}
  if not hs.fs.attributes(SESSIONS_DIR) then return out end

  for file in hs.fs.dir(SESSIONS_DIR) do
    if file:match("^%d+%.json$") then
      local ok, data = pcall(hs.json.read, SESSIONS_DIR .. "/" .. file)
      if ok and type(data) == "table" and type(data.pid) == "number"
        and data.kind == "interactive"   -- skip headless `claude -p` runs
        and data.entrypoint == "cli"     -- skip anything that isn't the CLI
      then
        if not LABEL[data.status] then data.status = "busy" end
        out[#out + 1] = data
      end
    end
  end
  return out
end

-- Session files outlive a crashed session, so every candidate PID is verified.
-- Two notes on why it is done this way:
--   * `pgrep` is unusable here — it omits ancestors of the calling process,
--     which would hide the very session the user is typing in.
--   * comm is compared to "claude" so a recycled PID cannot impersonate a
--     session, and only candidate PIDs are queried to keep this ~10ms.
local function keep_live(candidates)
  if #candidates == 0 then return {} end

  local pids = {}
  for _, s in ipairs(candidates) do pids[#pids + 1] = tostring(s.pid) end

  local live = {}
  local out = hs.execute("/bin/ps -o pid=,comm= -p " .. table.concat(pids, ","))
  for line in (out or ""):gmatch("[^\n]+") do
    local pid, comm = line:match("^%s*(%d+)%s+(.-)%s*$")
    if pid and comm and ((comm:match("([^/]+)$") or comm) == "claude") then
      live[tonumber(pid)] = true
    end
  end

  local kept = {}
  for _, s in ipairs(candidates) do
    if live[s.pid] then kept[#kept + 1] = s end
  end
  return kept
end

local function current_sessions()
  local sessions = keep_live(read_session_files())
  table.sort(sessions, function(a, b)
    local ra, rb = RANK[a.status] or 9, RANK[b.status] or 9
    if ra ~= rb then return ra < rb end
    return (a.startedAt or 0) < (b.startedAt or 0)
  end)
  return sessions
end

-- Most urgent state, plus how many sessions share it.
local function summarise(sessions)
  if #sessions == 0 then return "none", 0 end
  local top = sessions[1].status
  local count = 0
  for _, s in ipairs(sessions) do
    if s.status == top then count = count + 1 end
  end
  return top, count
end

-- ── Formatting ──────────────────────────────────────────────────────────────
local function ago(ms)
  if type(ms) ~= "number" then return "" end
  local secs = math.max(0, math.floor(hs.timer.secondsSinceEpoch() - (ms / 1000)))
  if secs < 60 then return secs .. "s" end
  if secs < 3600 then return math.floor(secs / 60) .. "m" end
  return math.floor(secs / 3600) .. "h"
end

-- Character-aware truncation, so a long title cannot make the menu absurdly
-- wide and cannot be cut mid-codepoint.
local function truncate(str, max)
  local len = utf8.len(str)
  if not len or len <= max then return str end
  return str:sub(1, utf8.offset(str, max) - 1) .. "\u{2026}"
end

-- A menu item's `title` colour is text, and NSMenu's vibrancy effect washes
-- near-white/near-black text out to grey. Rendering the dot as a small bitmap
-- (the same technique `build_icon` uses for the mascot) sidesteps that, so the
-- dropdown dots reliably match the mascot's colours.
local DOT_SIZE = 10
local dot_cache = {}

local function build_dot(status)
  local body = COLORS[status] or COLORS.busy
  local canvas = hs.canvas.new({ x = 0, y = 0, w = DOT_SIZE, h = DOT_SIZE })
  canvas[1] = {
    type = "oval",
    action = "fill",
    fillColor = body,
    frame = { x = 0, y = 0, w = DOT_SIZE, h = DOT_SIZE },
  }
  local image = canvas:imageFromCanvas()
  canvas:delete()
  return image:setSize({ w = DOT_SIZE, h = DOT_SIZE })
end

local function dot_icon_for(status)
  if not dot_cache[status] then dot_cache[status] = build_dot(status) end
  return dot_cache[status]
end

-- ── Focusing a session's terminal ───────────────────────────────────────────
local function shell_quote(str)
  return "'" .. tostring(str):gsub("'", "'\\''") .. "'"
end

-- Claude Code names a session's transcript after its sessionId, under a project
-- directory derived from the cwd with "/" replaced by "-".
local function transcript_path(session)
  if not session.sessionId or not session.cwd then return nil end
  local slug = session.cwd:gsub("/", "-")
  local path = string.format("%s/.claude/projects/%s/%s.jsonl", HOME, slug, session.sessionId)
  return hs.fs.attributes(path) and path or nil
end

-- The terminal tab title is Claude Code's generated conversation title (plus a
-- status glyph), and that title is recorded in the transcript as "aiTitle".
-- It is the only thing linking a session to its tab — the session file has no
-- window or tty identifier the terminal exposes.
local function ai_title(session)
  local path = transcript_path(session)
  if not path then return nil end
  local out = hs.execute(string.format(
    [[/usr/bin/grep -o '"aiTitle":"[^"]*"' %s | tail -1]], shell_quote(path)))
  local title = out and out:match('"aiTitle":"(.-)"')
  if not title or title == "" then return nil end
  return (title:gsub("\\(.)", "%1"))  -- undo JSON escaping of quotes/backslashes
end

-- Walk up from the session PID until a PID belongs to a GUI application; that
-- is the terminal hosting it. Works for whatever terminal is in use, not just
-- Ghostty.
local function owning_app(pid)
  local current, hops = pid, 0
  while current and current > 1 and hops < 12 do
    local app = hs.application.applicationForPID(current)
    if app then return app end
    local out = hs.execute("/bin/ps -o ppid= -p " .. tostring(current))
    current = tonumber((out or ""):match("%d+"))
    hops = hops + 1
  end
  return nil
end

local function select_tab(app, title)
  local ax = hs.axuielement.applicationElement(app)
  if not ax then return false end
  for _, window in ipairs(ax:attributeValue("AXWindows") or {}) do
    for _, child in ipairs(window:attributeValue("AXChildren") or {}) do
      if child:attributeValue("AXRole") == "AXTabGroup" then
        for _, tab in ipairs(child:attributeValue("AXChildren") or {}) do
          local label = tab:attributeValue("AXTitle")
          if label and label:find(title, 1, true) then
            window:performAction("AXRaise")
            tab:performAction("AXPress")
            return true
          end
        end
      end
    end
  end
  return false
end

-- Bring a session's terminal to the front, selecting its tab where we can
-- identify it. Falls back to just activating the terminal.
local function focus_session(session, title)
  local app = owning_app(session.pid) or hs.application.get("Ghostty")
  if not app then return false end
  app:activate()

  title = title or ai_title(session)
  if not title then return false end   -- new session, no title generated yet
  return select_tab(app, title)
end

-- Built on click so the elapsed times are always current.
local function build_menu()
  local sessions = current_sessions()
  local items = {}

  if #sessions == 0 then
    items[#items + 1] = { title = "No Claude Code sessions", disabled = true }
  end

  for _, s in ipairs(sessions) do
    local project = (s.cwd or ""):match("([^/]+)$") or "?"
    local detail = string.format("   %s \u{00B7} %s \u{00B7} %s",
      project, LABEL[s.status], ago(s.statusUpdatedAt or s.updatedAt))

    -- Label with the conversation title, so entries read the same as the
    -- terminal's tab titles. Falls back to the derived session name until
    -- Claude Code has named the conversation.
    local title = ai_title(s)
    local label = truncate(title or s.name or ("pid " .. s.pid), 60)

    items[#items + 1] = {
      title = hs.styledtext.new(label, { font = { size = 13 } })
        .. hs.styledtext.new(detail, { color = COLORS.none, font = { size = 11 } }),
      image = dot_icon_for(s.status),
      fn = function() focus_session(s, title) end,
    }
  end

  items[#items + 1] = { title = "-" }
  items[#items + 1] = { title = "Reload indicator", fn = function() hs.reload() end }
  return items
end

-- ── Render ──────────────────────────────────────────────────────────────────
local function render()
  if not menubar_item then return end
  local sessions = current_sessions()
  local status, count = summarise(sessions)

  menubar_item:setIcon(icon_for(status), false)  -- false: keep our own colours
  if count > 1 then
    menubar_item:setTitle(hs.styledtext.new(tostring(count),
      { color = COLORS[status], font = { size = 11 } }))
  else
    menubar_item:setTitle("")
  end
end

-- ── Lifecycle ───────────────────────────────────────────────────────────────
function M.start()
  M.stop()

  menubar_item = hs.menubar.new()
  if not menubar_item then return end
  menubar_item:setMenu(build_menu)

  -- Claude Code rewrites the session file on every status change, so the
  -- watcher gives effectively instant updates. The timer is only a backstop
  -- for sessions that vanish without rewriting their file.
  watcher = hs.pathwatcher.new(SESSIONS_DIR, render)
  watcher:start()

  reap_timer = hs.timer.doEvery(REAP_SECONDS, render)
  render()
end

function M.stop()
  if reap_timer then reap_timer:stop(); reap_timer = nil end
  if watcher then watcher:stop(); watcher = nil end
  if menubar_item then menubar_item:delete(); menubar_item = nil end
  icon_cache = {}
  dot_cache = {}
end

-- Introspection helper: reports what the indicator currently shows.
function M.status()
  local sessions = current_sessions()
  local status, count = summarise(sessions)
  local lines = {
    "menubar item: " .. tostring(menubar_item ~= nil),
    "in menubar: " .. tostring(menubar_item and menubar_item:isInMenuBar()),
    string.format("icon: %s%s", status, count > 1 and (" x" .. count) or ""),
    "sessions: " .. #sessions,
  }
  for _, s in ipairs(sessions) do
    lines[#lines + 1] = string.format("  %s [%s] %s pid=%d",
      s.name or "?", s.status, s.cwd or "?", s.pid)
  end
  return table.concat(lines, "\n")
end

-- Plain-text preview of the dropdown, for troubleshooting from `hs -c`.
function M.menu_preview()
  local lines = {}
  for _, item in ipairs(build_menu()) do
    local t = item.title
    lines[#lines + 1] = (type(t) == "string") and t or t:getString()
  end
  return table.concat(lines, "\n")
end

-- Focus a session's terminal by PID (exposed for testing from `hs -c`).
function M.focus(pid)
  for _, s in ipairs(current_sessions()) do
    if s.pid == pid then
      return string.format("focus %d (%s): tab_selected=%s",
        pid, s.name or "?", tostring(focus_session(s)))
    end
  end
  return "no live session with pid " .. tostring(pid)
end

-- Writes the state icons to PNGs so they can be eyeballed outside the menubar.
function M.dump_icons(dir)
  local written = {}
  for _, status in ipairs({ "busy", "idle", "waiting", "none" }) do
    local path = string.format("%s/icon-%s.png", dir, status)
    if build_icon(status):saveToFile(path) then written[#written + 1] = path end
  end
  return table.concat(written, "\n")
end

return M
