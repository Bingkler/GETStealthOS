-- ==========================================
-- Stealth OS v10.9 UI 渲染引擎 ("Midnight Glass" 视觉大修)
-- 特性：
--   1. 三套内置高级调色板主题（午夜暗蓝 Midnight / 赛博霓虹 Cyber / 经典原版 Classic）
--   2. 现代化分体色条暗色卡片（Split-Accent Card Tiles），彻底告别刺眼大色块
--   3. 精致状态顶栏（实时状态灯 ● + 胶囊锁屏键）与自适应 UTF-8 渲染引擎
-- ==========================================

local UI = {
    w = 26,
    h = 20,
    buf = nil,
    hitboxes = {},
    ucharMode = "byte_nil",
    theme = "midnight",
    THEMES = { "midnight", "cyber", "classic" }
}

local PALETTES = {
    midnight = {
        [colors.black]     = 0x0B0F19, -- 深邃午夜黑底
        [colors.gray]      = 0x1A2234, -- 现代磨砂暗蓝灰卡片底
        [colors.brown]     = 0x2B364E, -- 次级抬升卡片 / 柔和边框
        [colors.lightGray] = 0x8B9BB8, -- 柔和冷灰次级文字
        [colors.white]     = 0xF1F5F9, -- 清爽柔白主文字
        [colors.blue]      = 0x2563EB, -- 现代皇家蓝
        [colors.lightBlue] = 0x38BDF8, -- 晴空高光蓝
        [colors.cyan]      = 0x06B6D4, -- 电光青
        [colors.lime]      = 0x22C55E, -- 翡翠绿
        [colors.green]     = 0x15803D, -- 深邃松绿
        [colors.yellow]    = 0xFACC15, -- 琥珀暖金
        [colors.orange]    = 0xF97316, -- 落日活力橙
        [colors.red]       = 0xEF4444, -- 珊瑚警示红
        [colors.magenta]   = 0xEC4899, -- 玫瑰洋红
        [colors.purple]    = 0x8B5CF6, -- 柔和极光紫
        [colors.pink]      = 0xF472B6  -- 樱花粉
    },
    cyber = {
        [colors.black]     = 0x070812, -- 极深星空黑
        [colors.gray]      = 0x151932, -- 深靛蓝赛博卡片
        [colors.brown]     = 0x262C52, -- 赛博网格线/次级面板
        [colors.lightGray] = 0x8E97C2, -- 霓虹冷灰
        [colors.white]     = 0xF8FAFC, -- 亮白
        [colors.blue]      = 0x3B82F6, -- 赛博亮蓝
        [colors.lightBlue] = 0x60A5FA, -- 冰蓝
        [colors.cyan]      = 0x00E5FF, -- 霓虹青
        [colors.lime]      = 0x00E676, -- 霓虹翡翠绿
        [colors.green]     = 0x0F766E, -- 暗青绿
        [colors.yellow]    = 0xFFE066, -- 霓虹亮黄
        [colors.orange]    = 0xFF8A00, -- 激光橙
        [colors.red]       = 0xFF3366, -- 赛博桃红
        [colors.magenta]   = 0xE040FB, -- 霓虹紫红
        [colors.purple]    = 0xA855F7, -- 电子紫
        [colors.pink]      = 0xFF6EC7  -- 荧光粉
    }
}

function UI.applyTheme(themeId)
    if themeId ~= "midnight" and themeId ~= "cyber" and themeId ~= "classic" then
        themeId = "midnight"
    end
    UI.theme = themeId
    if not (term.isColor and term.isColor() and term.setPaletteColor) then return end

    local pal = PALETTES[themeId]
    if pal then
        for col, hex in pairs(pal) do
            pcall(term.setPaletteColor, col, hex)
        end
    elseif term.nativePaletteColor then
        for i = 0, 15 do
            local col = 2 ^ i
            local r, g, b = term.nativePaletteColor(col)
            if r then pcall(term.setPaletteColor, col, r, g, b) end
        end
    end
end

function UI.nextTheme(cur)
    for i, t in ipairs(UI.THEMES) do
        if t == cur then return UI.THEMES[(i % #UI.THEMES) + 1] end
    end
    return "midnight"
end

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
    UI.applyTheme(UI.theme)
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

function UI.card(x, y, w, h, accentCol, bgCol)
    local b = UI.buf
    bgCol = bgCol or colors.gray
    for r = 0, h - 1 do
        b.setCursorPos(x, y + r)
        if accentCol then
            b.setBackgroundColor(accentCol) b.write(" ")
            b.setBackgroundColor(bgCol)     b.write(string.rep(" ", math.max(0, w - 1)))
        else
            b.setBackgroundColor(bgCol)     b.write(string.rep(" ", math.max(0, w)))
        end
    end
    b.setBackgroundColor(colors.black)
end

function UI.bar(x, y, width, ratio, col)
    if width <= 0 then return end
    local b = UI.buf
    ratio = math.max(0, math.min(1, ratio or 0))
    local f = math.floor(width * ratio + 0.5)
    b.setCursorPos(x, y)
    b.setBackgroundColor(col) b.write(string.rep(" ", f))
    b.setBackgroundColor(colors.brown) b.write(string.rep(" ", width - f))
    b.setBackgroundColor(colors.black)
end

function UI.header(ctx, title, bg, fg, showLock)
    local sigOk, sp = ctx.net.sigInfo()
    local b, w = UI.buf, UI.w
    b.setCursorPos(1, 1) b.setBackgroundColor(bg) b.setTextColor(fg) b.write(string.rep(" ", w))
    local lockLbl = " " .. ctx.tr("lock") .. " "
    local lw = UI.ulen(lockLbl)
    local canLock = showLock and (ctx.cfg.pin ~= nil) and (ctx.cfg.cloudActivated == true)
    local res = canLock and (lw + 3) or 3
    b.setCursorPos(1, 1) b.write(UI.clip(title, w - res))

    local sx = canLock and (w - lw - 1) or (w - 1)
    b.setCursorPos(sx, 1)
    if ctx.auth.status == "active" then
        local dotCol = sigOk and ((bg == colors.lime or bg == colors.green) and colors.white or colors.lime) or (bg == colors.red and colors.yellow or colors.red)
        b.setTextColor(dotCol)
        b.write(sigOk and "●" or "!")
    else
        local dotCol = (bg == colors.cyan or bg == colors.lightBlue) and colors.blue or colors.cyan
        b.setTextColor(dotCol)
        b.write("●")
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

-- 现代化分体色条暗色卡片（Split-Accent Card）：
--   顶部 1 行：应用专属主题色徽章条 + 居中图标
--   下 2 行：磨砂暗蓝灰卡片底 + 左侧 1 格主题色条 + 清晰柔白标题 + 柔和副标题/角标
function UI.smallTile(x, y, tw, bg, icFg, ttFg, sbFg, icon, title, sub, badgeTxt, badgeCol, kind, val)
    local b = UI.buf
    local isSortSel = (kind == "sys_sort_pick" and bg == colors.yellow and sbFg == colors.red)
    local isDisabled = (bg == colors.gray)

    if isSortSel then
        -- 排序编辑态高亮选中：整卡金黄强调
        for r = 0, 2 do
            b.setCursorPos(x, y + r) b.setBackgroundColor(colors.yellow) b.write(string.rep(" ", tw))
        end
        b.setBackgroundColor(colors.yellow)
        b.setCursorPos(x, y)     b.setTextColor(colors.black) b.write(UI.center(icon, tw))
        b.setCursorPos(x, y + 1) b.setTextColor(colors.black) b.write(UI.center(title, tw))
        b.setCursorPos(x, y + 2) b.setTextColor(colors.red)   b.write(UI.center(badgeTxt or sub, tw))
    else
        local topBg = isDisabled and colors.brown or bg
        local barCol = isDisabled and colors.brown or bg
        local cardBg = colors.gray
        local topIconFg = isDisabled and colors.lightGray or icFg
        local mainTitleFg = isDisabled and colors.lightGray or colors.white
        local subTextFg = colors.lightGray

        -- Row 0: 顶部色彩图标徽章条
        b.setCursorPos(x, y)
        b.setBackgroundColor(topBg)
        b.setTextColor(topIconFg)
        b.write(UI.center(icon, tw))

        -- Row 1: 暗色卡片主体 - 应用名称
        b.setCursorPos(x, y + 1)
        b.setBackgroundColor(barCol) b.write(" ")
        b.setBackgroundColor(cardBg) b.setTextColor(mainTitleFg)
        b.write(UI.center(title, tw - 1))

        -- Row 2: 暗色卡片主体 - 副标题或高亮状态角标
        b.setCursorPos(x, y + 2)
        b.setBackgroundColor(barCol) b.write(" ")
        b.setBackgroundColor(cardBg)
        if badgeTxt then
            local bCol = badgeCol or colors.yellow
            if bCol == colors.black then bCol = colors.orange end
            b.setTextColor(bCol)
            b.write(UI.center(badgeTxt, tw - 1))
        else
            b.setTextColor(subTextFg)
            b.write(UI.center(sub, tw - 1))
        end
    end

    b.setBackgroundColor(colors.black)
    UI.addHit(x, x + tw - 1, y, y + 2, kind, val)
end

return UI
