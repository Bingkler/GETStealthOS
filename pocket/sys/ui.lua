-- ==========================================
-- Stealth OS v10.0 UI 渲染与自适应 UTF-8 引擎
-- 兼容 CC: Tweaked Unicode Support 模组
-- ==========================================

local UI = {
    w = 26,
    h = 20,
    buf = nil,
    hitboxes = {},
    ucharMode = "byte_nil"
}

function UI.detectCharMode()
    local probe = "你好"
    if probe:sub(1, 1) == "你" and probe:sub(2, 2) == "好" then
        UI.ucharMode = "char_sub"
        return
    end
    if probe:byte(4) ~= nil and probe:sub(1, 3) == "你" and probe:sub(4, 6) == "好" then
        UI.ucharMode = "byte_nil"
        return
    end
    local gm = {}
    for c in probe:gmatch("[%z\1-\127\194-\244][\128-\191]*") do table.insert(gm, c) end
    if #gm == 2 and table.concat(gm) == probe then
        UI.ucharMode = "gmatch"
        return
    end
    if utf8 and utf8.codes then
        local ok, t = pcall(function()
            local r = {}
            for _, cp in utf8.codes(probe) do table.insert(r, utf8.char(cp)) end
            return r
        end)
        if ok and #t == 2 and table.concat(t) == probe then
            UI.ucharMode = "utf8"
            return
        end
    end
    UI.ucharMode = "byte_nil"
end

function UI.init()
    UI.detectCharMode()
    UI.w, UI.h = term.getSize()
    UI.buf = window.create(term.current(), 1, 1, UI.w, UI.h, false)
end

function UI.uchars(str)
    str = tostring(str or "")
    local res = {}
    local m = UI.ucharMode
    if m == "char_sub" then
        for i = 1, #str do res[i] = str:sub(i, i) end
    elseif m == "gmatch" then
        for c in str:gmatch("[%z\1-\127\194-\244][\128-\191]*") do table.insert(res, c) end
    elseif m == "utf8" then
        local ok = pcall(function()
            for _, cp in utf8.codes(str) do table.insert(res, utf8.char(cp)) end
        end)
        if not ok then
            for i = 1, #str do res[i] = str:sub(i, i) end
        end
    else
        local i = 1
        while true do
            local b = str:byte(i)
            if not b then break end
            local n = (b >= 240 and 4) or (b >= 224 and 3) or (b >= 192 and 2) or 1
            table.insert(res, str:sub(i, i + n - 1))
            i = i + n
        end
    end
    return res
end

function UI.ulen(str)
    return #UI.uchars(str)
end

function UI.clip(str, maxLen)
    str = tostring(str or "")
    if maxLen <= 0 then return "" end
    local chs = UI.uchars(str)
    if #chs <= maxLen then return str end
    if maxLen <= 2 then return table.concat(chs, "", 1, maxLen) end
    return table.concat(chs, "", 1, maxLen - 2) .. ".."
end

function UI.center(str, width)
    local s = UI.clip(str, width)
    local n = UI.ulen(s)
    local l = math.max(0, math.floor((width - n) / 2))
    local r = math.max(0, width - n - l)
    return string.rep(" ", l) .. s .. string.rep(" ", r)
end

function UI.pushWrapped(lines, prefix, text, col, maxW)
    local full = prefix .. tostring(text or "")
    local chs = UI.uchars(full)
    if #chs <= maxW then
        table.insert(lines, { text = full, color = col })
        return
    end
    table.insert(lines, { text = table.concat(chs, "", 1, maxW), color = col })
    local idx = maxW + 1
    local step = math.max(5, maxW - 1)
    while idx <= #chs do
        local stop = math.min(#chs, idx + step - 1)
        table.insert(lines, { text = " " .. table.concat(chs, "", idx, stop), color = col })
        idx = stop + 1
    end
end

function UI.beginFrame()
    UI.w, UI.h = term.getSize()
    UI.buf.reposition(1, 1, UI.w, UI.h)
    UI.hitboxes = {}
    UI.buf.setVisible(false)
    UI.buf.setBackgroundColor(colors.black)
    UI.buf.clear()
    return UI.buf, UI.w, UI.h
end

function UI.endFrame()
    UI.buf.setVisible(true)
end

function UI.addHit(x1, x2, y1, y2, kind, val)
    table.insert(UI.hitboxes, { x1 = x1, x2 = x2, y1 = y1, y2 = y2, kind = kind, val = val })
end

function UI.hitTest(x, y)
    for _, hb in ipairs(UI.hitboxes) do
        if y >= hb.y1 and y <= hb.y2 and x >= hb.x1 and x <= hb.x2 then
            return hb
        end
    end
    return nil
end

function UI.btn(x, y, lbl, bg, fg, kind, val)
    local b = UI.buf
    b.setCursorPos(x, y)
    b.setBackgroundColor(bg)
    b.setTextColor(fg)
    b.write(lbl)
    b.setBackgroundColor(colors.black)
    UI.addHit(x, x + UI.ulen(lbl) - 1, y, y, kind, val)
end

function UI.bar(x, y, width, ratio, col)
    if width <= 0 then return end
    local b = UI.buf
    ratio = math.max(0, math.min(1, ratio or 0))
    local f = math.floor(width * ratio + 0.5)
    b.setCursorPos(x, y)
    b.setBackgroundColor(col) b.write(string.rep(" ", f))
    b.setBackgroundColor(colors.gray) b.write(string.rep(" ", width - f))
    b.setBackgroundColor(colors.black)
end

function UI.header(ctx, title, bg, fg, showLock)
    local sigOk, sp = ctx.net.sigInfo()
    local b, w = UI.buf, UI.w
    b.setCursorPos(1, 1) b.setBackgroundColor(bg) b.setTextColor(fg) b.write(string.rep(" ", w))
    local lockLbl = ctx.tr("lock")
    local lw = UI.ulen(lockLbl)
    local canLock = showLock and (ctx.cfg.pin ~= nil) and (ctx.cfg.cloudActivated == true)
    local res = canLock and (lw + 3) or 3
    b.setCursorPos(1, 1) b.write(UI.clip(title, w - res))
    local sx = canLock and (w - lw - 1) or (w - 1)
    b.setCursorPos(sx, 1)
    if ctx.auth.status == "active" then
        b.setTextColor(sigOk and fg or (bg == colors.red and colors.yellow or colors.red))
        b.write(sigOk and sp or "!")
    else
        b.setTextColor((bg == colors.cyan or bg == colors.lightBlue) and colors.blue or colors.cyan)
        b.write("C")
    end
    if canLock then
        local lb = (bg == colors.red) and colors.black or colors.red
        local lf = (bg == colors.red) and colors.red or colors.white
        UI.btn(w - lw + 1, 1, lockLbl, lb, lf, "sys_lock_now", nil)
    end
    b.setBackgroundColor(colors.black)
end

function UI.footerBar(bg)
    local b = UI.buf
    b.setCursorPos(1, UI.h)
    b.setBackgroundColor(bg or colors.gray)
    b.write(string.rep(" ", UI.w))
    b.setBackgroundColor(colors.black)
end

function UI.smallTile(x, y, tw, bg, icFg, ttFg, sbFg, icon, title, sub, badgeTxt, badgeCol, kind, val)
    local b = UI.buf
    for r = 0, 2 do
        b.setCursorPos(x, y + r)
        b.setBackgroundColor(bg)
        b.write(string.rep(" ", tw))
    end
    b.setBackgroundColor(bg)
    b.setCursorPos(x, y)     b.setTextColor(icFg) b.write(UI.center(icon, tw))
    b.setCursorPos(x, y + 1) b.setTextColor(ttFg) b.write(UI.center(title, tw))
    b.setCursorPos(x, y + 2)
    if badgeTxt then
        b.setTextColor(badgeCol or colors.yellow)
        b.write(UI.center(badgeTxt, tw))
    else
        b.setTextColor(sbFg)
        b.write(UI.center(sub, tw))
    end
    b.setBackgroundColor(colors.black)
    UI.addHit(x, x + tw - 1, y, y + 2, kind, val)
end

return UI
