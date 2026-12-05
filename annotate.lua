-- rex-annotate (inline fork): annotate terminal output without a side pane.
--
--   require("annotate").setup()
--
-- Toggle annotate mode, select text in a pane, answer in the palette prompt.
-- The annotation is pasted straight into that pane's input (not sent):
--
--   > selected text
--   your note
--
-- The next annotation lands below it, after a blank line.

local M = {}

M.defaults = {
  keys = {
    mode = "cmd+shift+a", -- toggle annotate mode
  },
  -- "type": write into the pane as if typed, so Claude Code shows the text
  --   itself instead of a "[Pasted text #1 +4 lines]" chip you can't edit.
  -- "paste": one bracketed paste; safer for shells, collapsed by Claude Code.
  input = "type",
}

local DIR = os.getenv("XDG_STATE_HOME") or (os.getenv("HOME") .. "/.local/state")
-- Annotate mode is per session: it's "on" while that session's flag file
-- exists. The watcher polls it and exits once it's gone, so there's no pane
-- or PID to track.
local function flag_for(session_id)
  return DIR .. "/rex-annotate." .. session_id:gsub("[^%w-]", "-") .. ".on"
end
-- The clipboard can't tell which session a Cmd+C came from, so only one
-- watcher reads it: the one turned on last. Its token is kept here.
local CLIP_OWNER = DIR .. "/rex-annotate.clipboard"

-- pbpaste turns non-ASCII into "?" without a UTF-8 locale, and the server
-- (which runs this) starts with none.
local PBPASTE = { "/usr/bin/env", "LANG=en_US.UTF-8", "pbpaste" }

local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end

local function exists(path)
  local f = io.open(path)
  if f then f:close() return true end
  return false
end

-- Annotate mode has no pane, so the session label shows it instead.
local BADGE = "✎ ANNOTATE · "
local function set_badge(session_id, on)
  local r = rex.call("session.view", { session_id = session_id })
  local label = (r and r.label) or ""
  if label:sub(1, #BADGE) == BADGE then label = label:sub(#BADGE + 1) end
  if on then label = BADGE .. label end
  rex.call("session.set_label", { session_id = session_id, label = label })
end

-- Background watcher: listens for selections in the session and hands each
-- one, with the pane it came from, to annotate_add.
local WATCHER = [==[
local FLAG, TOKEN, SESSION, REX, CLIP_OWNER, PBPASTE = %q, %q, %q, %q, %q, { %q, %q, %q }
local T = "com.superlogical.terminal"
-- alive only while the flag holds our token: a quick off/on replaces it,
-- so an older watcher exits instead of doubling every prompt
local function alive()
  local f = io.open(FLAG)
  if not f then return false end
  local t = f:read("*a")
  f:close()
  return t == TOKEN
end
rex.session.attach{ session_id = SESSION }
rex.every(0.5, function() if not alive() then rex.stop(0) end end)
-- Two ways a selection reaches us, and one copy can arrive by both:
--   * events: Copy on Selection (selection_copied) and OSC 52 from TUIs
--     (clipboard_written) — they name the pane;
--   * the clipboard itself: Cmd+C in the app never reaches the server, so we
--     poll pbpaste and use the focused pane.
-- `prev`/`done_at` drop the second arrival of the same text.
local prev, done_at, busy = nil, 0, false
local function handle(text, session_id, block_id)
  if busy or not alive() then return end
  if not (text and text:match("%%S")) then return end
  if text == prev and os.time() - done_at <= 3 then return end
  prev, busy = text, true -- one prompt at a time
  rex.exec({ REX, "do", "annotate_add", "quote=" .. text,
    "session_id=" .. session_id, "block_id=" .. block_id })
  done_at, busy = os.time(), false
end

local function on_copy(method)
  return function(ctx, ev)
    local text = ev.text
    if not text and ev.id then -- large copies come in two steps
      local r = rex.block.call(T, method, { session_id = ctx.session_id, block_id = ctx.block_id, id = ev.id, max_bytes = 983040 })
      text = r and r.data
    end
    handle(text, ctx.session_id, ctx.block_id)
  end
end
rex.on("terminal.selection_copied", on_copy("blob_read"))
rex.on("terminal.clipboard_written", on_copy("clipboard_read"))

local function clipboard()
  local r = rex.exec(PBPASTE)
  return r and r.ok and r.stdout or nil
end
-- copies made in other apps (browser, editor) must not open the prompt
local function rex_in_front()
  local r = rex.exec({ "/bin/sh", "-c", "lsappinfo info -only name \"$(lsappinfo front)\"" })
  return r and r.ok and r.stdout:find('"Rex"', 1, true) ~= nil
end
local function focused_block()
  local v = rex.call("session.view", { session_id = SESSION })
  for _, w in ipairs(v and v.windows or {}) do
    if w.window_id == v.active_window_id then return w.focused_block_id end
  end
end
local function owns_clipboard()
  local f = io.open(CLIP_OWNER)
  if not f then return false end
  local t = f:read("*a")
  f:close()
  return t == TOKEN
end
local clip = clipboard() -- what was there before the mode started is not a copy
if clip then
  rex.every(0.5, function()
    if busy or not owns_clipboard() then return end
    local now = clipboard()
    if not now or now == clip then return end
    clip = now
    if not rex_in_front() then return end
    local block = focused_block()
    if block then handle(now, SESSION, block) end
  end)
end
]==]

local function rex_bin(override)
  for _, bin in ipairs({ override or "rex",
    os.getenv("HOME") .. "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex" }) do
    local r = rex.exec({ bin, "version" })
    if r and r.ok then return bin end
  end
  error("annotate: can't find the rex binary, set setup{ rex = \"/path/to/rex\" }")
end

-- One annotation: every quote line gets "> ", the note follows, and a blank
-- line after it so the next annotation starts its own block.
function M.format(quote, note)
  return "> " .. quote:gsub("\n", "\n> ") .. "\n" .. note .. "\n\n"
end

-- Palette rows are one line: fold whitespace and clip.
local function preview(s) s = s:gsub("%s+", " ") return #s > 80 and s:sub(1, 79) .. "…" or s end

function M.setup(opts)
  opts = opts or {}
  local input = opts.input or M.defaults.input
  local keys = {}
  for name, key in pairs(M.defaults.keys) do
    keys[name] = key
    if opts.keys and opts.keys[name] ~= nil then keys[name] = opts.keys[name] end
  end

  -- A plain text field: the note goes under the quote as typed.
  local function ask(quote)
    local typed = rex.ui.input{
      title = "Annotate",
      placeholder = "“" .. preview(quote) .. "” — your note",
    }
    if type(typed) == "table" then typed = typed.text end
    if typed == nil or trim(typed) == "" then return nil end
    return typed
  end

  rex.action{
    name = "annotate_add",
    title = "Annotate: Add Note to Copied Text",
    category = "Annotate",
    args = { quote = "string?", note = "string?", session_id = "string?", block_id = "string?" },
    run = function(ctx, args)
      local quote = args.quote
      if not quote then
        local r = rex.exec(PBPASTE)
        quote = r and r.ok and r.stdout or ""
      end
      quote = trim(quote)
      if quote == "" then
        rex.log("warn", "annotate: nothing selected or copied")
        return
      end
      local note = args.note or ask(quote)
      if note == nil then return end
      -- Into the pane the text came from: the agent gets it in its input
      -- box, nothing is sent until you press Enter yourself.
      -- Run by the watcher, this action has no session of its own (no
      -- REX_BLOCK), and block calls need one: attach to the pane's session.
      local sid = args.session_id or ctx.session_id
      local bid = args.block_id or ctx.block_id
      rex.call("session.attach", { session_id = sid })
      local text = M.format(quote:gsub("\r\n", "\n"), trim(note))
      local _, err
      if input == "paste" then
        _, err = rex.call("block.event", {
          session_id = sid, block_id = bid,
          event = { type = "paste", payload = { text = text } },
        })
      else
        -- Typed, a newline would be Enter and send the message. ESC+CR is
        -- Option+Enter, which Claude Code reads as "new line".
        _, err = rex.block.call("com.superlogical.terminal", "write", {
          session_id = sid, block_id = bid, data = (text:gsub("\n", "\27\r")),
        })
      end
      if err then error(err) end
    end,
  }

  rex.action{
    name = "annotate_mode",
    title = "Annotate: Toggle Annotate Mode",
    description = "While on, every mouse selection asks for a note and pastes it into that pane.",
    category = "Annotate",
    run = function(ctx)
      local flag = flag_for(ctx.session_id)
      if exists(flag) then
        os.remove(flag) -- the watcher notices within 0.5s and exits
        set_badge(ctx.session_id, false)
        return { mode = "off" }
      end
      rex.exec({ "mkdir", "-p", DIR })
      local token = tostring(os.time()) .. "-" .. tostring(math.random(1e9))
      for _, path in ipairs({ flag, CLIP_OWNER }) do
        local f = assert(io.open(path, "w"))
        f:write(token)
        f:close()
      end
      set_badge(ctx.session_id, true)
      local bin = rex_bin(opts.rex)
      local watcher = WATCHER:format(flag, token, ctx.session_id, bin, CLIP_OWNER, PBPASTE[1], PBPASTE[2], PBPASTE[3])
      assert(rex.exec.start({ bin, "do", "--all", "-e", watcher }, { detach = true }))
      return { mode = "on" }
    end,
  }

  for name, key in pairs(keys) do
    if key then rex.bind(key, "annotate_" .. name) end
  end
end

return M
