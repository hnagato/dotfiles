-- AI エージェントが設定する端末タイトルから、タブ名を自動で付ける
-- 起動: rex do ~/.config/rex/auto-tab-title.lua --all
-- 手動で付けたタブ名は上書きしない

local MAX_CHARS = 24

local AGENTS = { claude = true, copilot = true, codex = true }
for name in tostring((rex.args or {}).owners or ""):gmatch("[^,]+") do
  AGENTS[name] = true
end

-- window_id -> このスクリプトが最後に付けたラベル
local auto_labels = {}

local function utf8_truncate(s, max)
  local count, i = 0, 1
  while i <= #s do
    count = count + 1
    if count > max then
      return s:sub(1, i - 1) .. "…"
    end
    local c = s:byte(i)
    if c >= 0xF0 then i = i + 4
    elseif c >= 0xE0 then i = i + 3
    elseif c >= 0xC0 then i = i + 2
    else i = i + 1 end
  end
  return s
end

local function clean_title(title)
  local t = title
  t = t:gsub("%s+%-%s+GitHub Copilot$", "")
  t = t:gsub("%s+⑂.*$", "")
  -- 先頭の ✳ や点字スピナーなど U+2000-U+2FFF の記号と空白を除く
  while true do
    local stripped = t:gsub("^\226[\128-\191][\128-\191]", ""):gsub("^%s+", "")
    if stripped == t then break end
    t = stripped
  end
  t = t:gsub("%s+$", "")
  if t == "" then return nil end
  return utf8_truncate(t, MAX_CHARS)
end

local function is_default_label(label, owner)
  return label == nil or label == ""
    or label:match("^Window %x+$") ~= nil
    or label == owner
    or AGENTS[label] ~= nil
end

local function find_window(view, block_id)
  for _, w in ipairs(view.windows or {}) do
    for _, layer in ipairs(w.layers or {}) do
      for _, b in ipairs(layer.blocks or {}) do
        if b.block_id == block_id then return w end
      end
    end
  end
end

rex.on("terminal.title_changed", function(ctx, ev)
  local owner = ev.owner and ev.owner.name
  if not owner or not AGENTS[owner] then return end

  local label = clean_title(ev.title or "")
  if not label then return end

  local view, err = rex.session.view{ session_id = ctx.session_id }
  if not view then rex.log("view failed: " .. tostring(err)) return end

  local w = find_window(view, ctx.block_id)
  if not w or w.focused_block_id ~= ctx.block_id then return end
  if w.label == label then return end

  local manual = w.label ~= auto_labels[w.window_id]
    and not is_default_label(w.label, owner)
  if manual then return end

  local ok, set_err = rex.session.set_window_label{
    session_id = ctx.session_id,
    window_id = w.window_id,
    label = label,
  }
  if ok then
    auto_labels[w.window_id] = label
  else
    rex.log("set_window_label failed: " .. tostring(set_err))
  end
end)
