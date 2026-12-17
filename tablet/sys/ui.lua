-- ==========================================
-- Stealth OS v11.4.3 UI 渲染引擎 (QuadWall 2x2 + 4x3 Cinema 主屏让权/收回) ("Aurora Tactile")
-- 升级亮点：
--   1. 四套内置高级调色板主题（午夜 Midnight / 极光 Aurora / 赛博 Cyber / 经典 Classic）
--   2. 全系统按钮/磁贴/列表行【按压反馈引擎】
--   3. v11.4.3 新增 suspendDisplay() / resumeDisplay() 与 cinemaActive 保护锁：
--      - 共享主屏模式 (1+11) 放映影院或 4x3 PPT 时，平板优雅让出外接主屏、自动将控制 HUD
--        退回主控电脑自带终端，绝不与渲染节点争抢屏幕或覆盖调色板；退出后秒速收回并重绘桌面
--      - 独立控屏模式 (12+1) 放映时，cinemaActive 锁定防止误熄黑同网线上的 12 块影院屏
--      - 支持 primaryMonPref 永久锁定平板日常主屏外设名
-- ==========================================

local DEV = require("sys.device")

local UI = {
    w = 26,
    h = 20,
    buf = nil,
    parent = nil,
    mon = nil,
    monSide = nil,
    primaryMonPref = nil, -- 显式锁定的平板主屏外设名 (e.g. "monitor_3" 或 "right")
    displayPref = "auto",
    scalePref = "auto",   -- "auto" | 1.0 | 1.5 | 2.0 | 2.5
    curScale = 1.0,
    appScaleOverride = nil,
    ignoreResizeUntil = 0,
    autoScaleCache = {},
    wall = nil,           -- { tl, tr, bl, br, primary = "bl" }
    wallActive = false,
    suspended = false,    -- true = 共享主屏已让权给影院/4x3 PPT 节点，UI 改渲染至本机终端
    cinemaActive = false, -- true = 4x3 影院/PPT 活跃中，禁止 standbySecondaryMonitors 误熄屏
    SCALES = { "auto", 1.0, 1.5, 2.0, 2.5 },
    isTablet = (DEV.type == "tablet"),
    hitboxes = {},
    ucharMode = "byte_nil",
    theme = "midnight",
    THEMES = { "midnight", "aurora", "cyber", "classic" },
    pressed = nil,
    frameCount = 0
}

local PALETTES = {
    midnight = {
        [colors.black]     = 0x0A0E17,
        [colors.gray]      = 0x172033,
        [colors.brown]     = 0x283550,
        [colors.lightGray] = 0x8B9BB8,
        [colors.white]     = 0xF1F5F9,
        [colors.blue]      = 0x2563EB,
        [colors.lightBlue] = 0x38BDF8,
        [colors.cyan]      = 0x06B6D4,
        [colors.lime]      = 0x22C55E,
        [colors.green]     = 0x15803D,
        [colors.yellow]    = 0xFACC15,
        [colors.orange]    = 0xF97316,
        [colors.red]       = 0xEF4444,
        [colors.magenta]   = 0xEC4899,
        [colors.purple]    = 0x8B5CF6,
        [colors.pink]      = 0xF472B6
    },
    aurora = {
        [colors.black]     = 0x071217,
        [colors.gray]      = 0x10242D,
        [colors.brown]     = 0x1C3B48,
        [colors.lightGray] = 0x88B4C2,
        [colors.white]     = 0xF0FDFA,
        [colors.blue]      = 0x0284C7,
        [colors.lightBlue] = 0x38BDF8,
        [colors.cyan]      = 0x14F1D9,
        [colors.lime]      = 0x34D399,
        [colors.green]     = 0x0F766E,
        [colors.yellow]    = 0xFDE047,
        [colors.orange]    = 0xFB923C,
        [colors.red]       = 0xF43F5E,
        [colors.magenta]   = 0xE879F9,
        [colors.purple]    = 0x818CF8,
        [colors.pink]      = 0xF9A8D4
    },
    cyber = {
        [colors.black]     = 0x0D061A,
        [colors.gray]      = 0x1E1138,
        [colors.brown]     = 0x341E5E,
        [colors.lightGray] = 0xA78BFA,
        [colors.white]     = 0xFDF4FF,
        [colors.blue]      = 0x6366F1,
        [colors.lightBlue] = 0x00F0FF,
        [colors.cyan]      = 0x00E5FF,
        [colors.lime]      = 0x39FF14,
        [colors.green]     = 0x10B981,
        [colors.yellow]    = 0xFFE600,
        [colors.orange]    = 0xFF6B00,
        [colors.red]       = 0xFF2A6D,
        [colors.magenta]   = 0xFF2E97,
        [colors.purple]    = 0xC026D3,
        [colors.pink]      = 0xFF77E9
    }
}

local ucCache = {}
local ucOrder = {}
local UC_CACHE_MAX = 160

local function setPalRgb(col, r, g, b)
    if UI.buf and UI.buf.setPaletteColor then
        pcall(UI.buf.setPaletteColor, col, r, g, b)
    end
    -- 处于共享主屏让权状态 (suspended) 时，严禁向外部 monitor 写调色板，防止干扰影院节点！
    if (not UI.suspended) and UI.parent and UI.parent.setPaletteColor then
        pcall(UI.parent.setPaletteColor, col, r, g, b)
    end
    if term.setPaletteColor then
        pcall(term.setPaletteColor, col, r, g, b)
    end
end

local function isColorMonitorSide(side)
    if type(side) ~= "string" or side == "" then return nil end
    if not peripheral.isPresent(side) then return nil end
    local isMon = (peripheral.hasType and peripheral.hasType(side, "monitor")) or (peripheral.getType(side) == "monitor")
    if not isMon then return nil end
    local m = peripheral.wrap(side)
    if m and type(m.isColor) == "function" and m.isColor() then return m end
    return nil
end

function UI.listColorMonitors()
    local list = {}
    if DEV.type ~= "tablet" then return list end
    for _, side in ipairs(peripheral.getNames()) do
        local m = isColorMonitorSide(side)
        if m then
            local ok, mw, mh = pcall(m.getSize)
            local area = (ok and mw and mh) and (mw * mh) or 1
            table.insert(list, { side = side, mon = m, area = area, w = mw or 0, h = mh or 0 })
        end
    end
    table.sort(list, function(a, b) return tostring(a.side) < tostring(b.side) end)
    return list
end

function UI.setPrimaryMonitorPref(side)
    if type(side) == "string" and side ~= "" then
        UI.primaryMonPref = side
    else
        UI.primaryMonPref = nil
    end
end

function UI.setCinemaActive(active)
    UI.cinemaActive = (active == true)
end

function UI.setWallConfig(cfg)
    if type(cfg) == "table" and cfg.tl and cfg.tr and cfg.bl and cfg.br then
        local pk = cfg.primary
        if pk ~= "tl" and pk ~= "tr" and pk ~= "bl" and pk ~= "br" then pk = "bl" end
        UI.wall = { tl = cfg.tl, tr = cfg.tr, bl = cfg.bl, br = cfg.br, primary = pk }
    else
        UI.wall = nil
    end
end

function UI.getWallMonitors()
    if DEV.type ~= "tablet" or type(UI.wall) ~= "table" then return nil, 0 end
    local res = { sides = {}, primaryKey = UI.wall.primary or "bl" }
    local okCnt = 0
    for _, q in ipairs({ "tl", "tr", "bl", "br" }) do
        local side = UI.wall[q]
        local m = isColorMonitorSide(side)
        if m then
            res[q] = m
            res.sides[q] = side
            okCnt = okCnt + 1
        end
    end
    res.primarySide = res.sides[res.primaryKey]
    if okCnt < 4 then return nil, okCnt end
    return res, 4
end

-- 将所有非主屏的副显示器彻底熄屏黑底并关闭闪烁光标（平时仅允许主屏显示与操作；影院/4x3 PPT 活跃期间跳过！）
function UI.standbySecondaryMonitors()
    if DEV.type ~= "tablet" or UI.wallActive or UI.suspended or UI.cinemaActive then return end
    for _, item in ipairs(UI.listColorMonitors()) do
        if item.side ~= UI.monSide then
            local m = item.mon
            pcall(function()
                if m.setPaletteColor then m.setPaletteColor(colors.black, 0, 0, 0) end
                if m.setCursorBlink then m.setCursorBlink(false) end
                m.setBackgroundColor(colors.black)
                m.setTextColor(colors.black)
                m.clear()
            end)
        end
    end
end

local function findColorMonitor()
    if DEV.type ~= "tablet" then return nil, nil end
    -- 优先 1：显式锁定的平板主屏 (primaryMonPref)
    if type(UI.primaryMonPref) == "string" and UI.primaryMonPref ~= "" then
        local pm = isColorMonitorSide(UI.primaryMonPref)
        if pm then return pm, UI.primaryMonPref end
    end
    -- 优先 2：已配置 2x2 拼接墙时，锁定用户指定的主屏
    if type(UI.wall) == "table" then
        local pk = UI.wall.primary or "bl"
        local pSide = UI.wall[pk]
        local pm = isColorMonitorSide(pSide)
        if pm then return pm, pSide end
    end
    -- 优先 3：直贴本机六面的独立显示器优先于网线上的 monitor_X（兼容 12+1 独立控屏架构）
    for _, side in ipairs({ "front", "back", "left", "right", "top", "bottom" }) do
        local dm = isColorMonitorSide(side)
        if dm then return dm, side end
    end
    local best, bestSide, bestArea = nil, nil, 0
    for _, item in ipairs(UI.listColorMonitors()) do
        if item.area >= bestArea then
            best, bestSide, bestArea = item.mon, item.side, item.area
        end
    end
    return best, bestSide
end

local function drawHostMirrorNotice()
    if not UI.monSide or UI.suspended then return end
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.cyan)
    term.clear()
    term.setCursorPos(2, 2)
    term.write("STEALTH OS TABLET v11.4.3")
    term.setCursorPos(2, 4)
    term.setTextColor(colors.lime)
    term.write("Display -> Monitor [" .. tostring(UI.monSide) .. "] (" .. tostring(UI.w) .. "x" .. tostring(UI.h) .. ")")
    term.setCursorPos(2, 6)
    term.setTextColor(colors.white)
    term.write("Tap the monitor to interact.")
    term.setCursorPos(2, 7)
    term.setTextColor(colors.yellow)
    term.write("Type here for keyboard input!")
    term.setCursorPos(2, 9)
    term.setTextColor(colors.lightGray)
    term.write("Scale: " .. tostring(UI.curScale) .. "x | [F2] Display | [F3] Scale")
end

function UI.nextScale(cur)
    for i, s in ipairs(UI.SCALES) do
        if s == cur then return UI.SCALES[(i % #UI.SCALES) + 1] end
    end
    return "auto"
end

function UI.shouldIgnoreResize()
    return (os.epoch("utc") / 1000) < (UI.ignoreResizeUntil or 0)
end

local function applyMonScaleSafe(mon, targetScale)
    local cur = (type(mon.getTextScale) == "function") and mon.getTextScale() or nil
    if cur and math.abs(cur - targetScale) < 0.01 then
        return false
    end
    UI.ignoreResizeUntil = (os.epoch("utc") / 1000) + 0.85
    pcall(mon.setTextScale, targetScale)
    return true
end

-- 共享主屏模式让权：暂停向外部显示器输出，改为在主控电脑自带终端绘制控制界面
function UI.suspendDisplay()
    if UI.suspended then return end
    UI.suspended = true
    UI.ignoreResizeUntil = (os.epoch("utc") / 1000) + 1.5
    UI.parent = term.current()
    UI.w, UI.h = UI.parent.getSize()
    UI.buf = window.create(UI.parent, 1, 1, UI.w, UI.h, false)
    UI.applyTheme(UI.theme)
end

-- 共享主屏模式收回：重新接管平板外接主屏并恢复缩放与主题调色板
function UI.resumeDisplay()
    if not UI.suspended then return end
    UI.suspended = false
    UI.ignoreResizeUntil = (os.epoch("utc") / 1000) + 1.5
    UI.setupDisplay(UI.displayPref, UI.scalePref, false)
end

function UI.setupDisplay(pref, scalePref, forceProbe)
    if pref == "auto" or pref == "builtin" then UI.displayPref = pref end
    if scalePref ~= nil then UI.scalePref = scalePref end
    if UI.suspended then
        UI.parent = term.current()
        UI.w, UI.h = UI.parent.getSize()
        UI.buf = window.create(UI.parent, 1, 1, UI.w, UI.h, false)
        UI.applyTheme(UI.theme)
        return
    end
    local mon, side = nil, nil
    if DEV.type == "tablet" and UI.displayPref ~= "builtin" then
        mon, side = findColorMonitor()
    end
    if mon then
        local curSc = (type(mon.getTextScale) == "function" and mon.getTextScale()) or 1.0
        local cw, ch = mon.getSize()
        local physKey = tostring(side) .. ":" .. tostring(math.floor(cw * curSc / 2 + 0.5)) .. "x" .. tostring(math.floor(ch * curSc / 2 + 0.5))

        local chosenScale = 1.0
        local mw, mh = cw, ch
        local forced = UI.appScaleOverride
        if type(forced) == "number" and forced >= 0.5 and forced <= 5.0 then
            chosenScale = forced
            applyMonScaleSafe(mon, chosenScale)
            mw, mh = mon.getSize()
        elseif type(UI.scalePref) == "number" and UI.scalePref >= 0.5 and UI.scalePref <= 5.0 then
            chosenScale = UI.scalePref
            applyMonScaleSafe(mon, chosenScale)
            mw, mh = mon.getSize()
        else
            local cachedSc = (not forceProbe) and UI.autoScaleCache[physKey] or nil
            if cachedSc then
                chosenScale = cachedSc
                applyMonScaleSafe(mon, chosenScale)
                mw, mh = mon.getSize()
            else
                local found = false
                for _, sc in ipairs({ 3.0, 2.5, 2.0, 1.5, 1.0, 0.5 }) do
                    applyMonScaleSafe(mon, sc)
                    local tw, th = mon.getSize()
                    if tw >= 38 and th >= 20 then
                        chosenScale, mw, mh = sc, tw, th
                        found = true
                        break
                    end
                end
                if not found then
                    chosenScale = 0.5
                    applyMonScaleSafe(mon, 0.5)
                    mw, mh = mon.getSize()
                end
                UI.autoScaleCache[physKey] = chosenScale
            end
        end
        UI.curScale = chosenScale
        UI.mon = mon
        UI.monSide = side
        UI.parent = mon
        UI.w, UI.h = mw, mh
    else
        UI.curScale = 1.0
        UI.mon = nil
        UI.monSide = nil
        UI.parent = term.current()
        UI.w, UI.h = UI.parent.getSize()
    end
    UI.applyTheme(UI.theme)
    UI.buf = window.create(UI.parent, 1, 1, UI.w, UI.h, false)
    UI.applyTheme(UI.theme)
    if not UI.wallActive and not UI.cinemaActive then UI.standbySecondaryMonitors() end
    if UI.monSide then drawHostMirrorNotice() end
end

function UI.isValidTheme(themeId)
    return themeId == "midnight" or themeId == "aurora" or themeId == "cyber" or themeId == "classic"
end

function UI.applyTheme(themeId)
    if not UI.isValidTheme(themeId) then themeId = "midnight" end
    UI.theme = themeId
    if not (term.isColor and term.isColor()) then return end

    local pal = PALETTES[themeId]
    if pal then
        for col, hex in pairs(pal) do
            local r = (math.floor(hex / 65536) % 256) / 255
            local g = (math.floor(hex / 256) % 256) / 255
            local b = (hex % 256) / 255
            setPalRgb(col, r, g, b)
        end
    elseif term.nativePaletteColor then
        for i = 0, 15 do
            local col = 2 ^ i
            local r, g, b = term.nativePaletteColor(col)
            if r then setPalRgb(col, r, g, b) end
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

function UI.setAppScale(sc)
    if sc == UI.appScaleOverride then return end
    UI.appScaleOverride = (type(sc) == "number" and sc >= 0.5 and sc <= 5.0) and sc or nil
    if DEV.type == "tablet" and UI.monSide and not UI.suspended then
        UI.setupDisplay(UI.displayPref, UI.scalePref)
    end
end

function UI.enterWallMode(scale)
    local wm, cnt = UI.getWallMonitors()
    if not wm then return nil, cnt end
    local sc = (type(scale) == "number" and scale >= 0.5 and scale <= 5.0) and scale or 0.5
    UI.ignoreResizeUntil = (os.epoch("utc") / 1000) + 1.25
    UI.wallActive = true
    for _, q in ipairs({ "tl", "tr", "bl", "br" }) do
        local m = wm[q]
        pcall(function()
            if m.setCursorBlink then m.setCursorBlink(false) end
            applyMonScaleSafe(m, sc)
        end)
    end
    if UI.mon then
        UI.curScale = sc
        UI.w, UI.h = UI.mon.getSize()
        UI.buf = window.create(UI.parent, 1, 1, UI.w, UI.h, false)
    end
    return wm, 4
end

function UI.exitWallMode()
    if not UI.wallActive then return end
    UI.wallActive = false
    UI.appScaleOverride = nil
    UI.ignoreResizeUntil = (os.epoch("utc") / 1000) + 1.25
    UI.setupDisplay(UI.displayPref, UI.scalePref)
    UI.standbySecondaryMonitors()
end

function UI.init(displayPref, scalePref)
    UI.detectCharMode()
    UI.setupDisplay(displayPref or "auto", scalePref or "auto")
end

function UI.uchars(str)
    str = tostring(str or "")
    local cached = ucCache[str]
    if cached then
        local cp = {}
        for i = 1, #cached do cp[i] = cached[i] end
        return cp
    end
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
    if #str <= 96 then
        local saved = {}
        for i = 1, #res do saved[i] = res[i] end
        ucCache[str] = saved
        table.insert(ucOrder, str)
        if #ucOrder > UC_CACHE_MAX then
            local old = table.remove(ucOrder, 1)
            ucCache[old] = nil
        end
    end
    return res
end

function UI.ulen(str)
    str = tostring(str or "")
    local cached = ucCache[str]
    if cached then return #cached end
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

function UI.setPressed(hb, active)
    if not hb then UI.pressed = nil return end
    UI.pressed = {
        x1 = hb.x1, x2 = hb.x2, y1 = hb.y1, y2 = hb.y2,
        kind = hb.kind, val = hb.val,
        hb = hb,
        active = (active ~= false),
        customPainted = false,
        at = os.epoch("utc") / 1000
    }
end

function UI.clearPressed()
    UI.pressed = nil
end

function UI.pointInHit(hb, x, y)
    if not hb then return false end
    return y >= hb.y1 and y <= hb.y2 and x >= hb.x1 and x <= hb.x2
end

function UI.isPressedRect(x1, x2, y1, y2, kind)
    local p = UI.pressed
    if not p or not p.active then return false end
    return p.kind == kind and p.x1 == x1 and p.x2 == x2 and p.y1 == y1 and p.y2 == y2
end

function UI.beginFrame()
    local par = UI.parent or term.current()
    UI.w, UI.h = par.getSize()
    UI.buf.reposition(1, 1, UI.w, UI.h)
    UI.hitboxes = {}
    if UI.pressed then UI.pressed.customPainted = false end
    UI.buf.setVisible(false)
    UI.buf.setBackgroundColor(colors.black)
    UI.buf.clear()
    UI.frameCount = UI.frameCount + 1
    return UI.buf, UI.w, UI.h
end

local function applyGenericPressOverlay()
    local p = UI.pressed
    if not p or not p.active or p.customPainted then return end
    local b = UI.buf
    if type(b.getLine) ~= "function" or type(b.blit) ~= "function" then return end

    local x1 = math.max(1, math.min(UI.w, p.x1))
    local x2 = math.max(x1, math.min(UI.w, p.x2))
    local y1 = math.max(1, math.min(UI.h, p.y1))
    local y2 = math.max(y1, math.min(UI.h, p.y2))

    pcall(function()
        for y = y1, y2 do
            local txt, fg, bg = b.getLine(y)
            if type(txt) == "string" and type(fg) == "string" and type(bg) == "string" then
                local chs = UI.uchars(txt)
                if #chs >= x2 and #fg >= x2 and #bg >= x2 then
                    local segTxt = table.concat(chs, "", x1, x2)
                    local segFg = fg:sub(x1, x2)
                    local segBg = bg:sub(x1, x2)
                    local newBg = segBg:gsub("[7f]", "c")
                    if x2 > x1 then
                        newBg = "4" .. newBg:sub(2)
                    else
                        newBg = "4"
                    end
                    local newFg = segFg
                    if segFg:sub(1, 1) == "4" then newFg = "f" .. segFg:sub(2) end
                    b.setCursorPos(x1, y)
                    b.blit(segTxt, newFg, newBg)
                end
            end
        end
    end)
end

function UI.endFrame()
    applyGenericPressOverlay()
    UI.buf.setVisible(true)
end

function UI.addHit(x1, x2, y1, y2, kind, val)
    table.insert(UI.hitboxes, { x1 = x1, x2 = x2, y1 = y1, y2 = y2, kind = kind, val = val })
end

function UI.hitTest(x, y)
    for i = #UI.hitboxes, 1, -1 do
        local hb = UI.hitboxes[i]
        if y >= hb.y1 and y <= hb.y2 and x >= hb.x1 and x <= hb.x2 then
            return hb
        end
    end
    return nil
end

function UI.btn(x, y, lbl, bg, fg, kind, val)
    local b = UI.buf
    local x2 = x + UI.ulen(lbl) - 1
    local pressed = UI.isPressedRect(x, x2, y, y, kind)
    local drawBg, drawFg = bg, fg
    if pressed then
        UI.pressed.customPainted = true
        if bg == colors.white then
            drawBg, drawFg = colors.yellow, colors.black
        elseif bg == colors.yellow then
            drawBg, drawFg = colors.white, colors.black
        else
            drawBg, drawFg = colors.white, colors.black
        end
    end
    b.setCursorPos(x, y)
    b.setBackgroundColor(drawBg)
    b.setTextColor(drawFg)
    b.write(lbl)
    b.setBackgroundColor(colors.black)
    UI.addHit(x, x2, y, y, kind, val)
end

function UI.bigBtn(x, y, bw, bh, lbl, bg, fg, kind, val)
    bh = math.max(1, bh or 3)
    local b = UI.buf
    local x2, y2 = x + bw - 1, y + bh - 1
    local pressed = UI.isPressedRect(x, x2, y, y2, kind)
    local drawBg, drawFg = bg, fg
    if pressed then
        UI.pressed.customPainted = true
        drawBg = (bg == colors.white) and colors.yellow or colors.white
        drawFg = colors.black
    end
    local midY = y + math.floor((bh - 1) / 2)
    local blank = string.rep(" ", math.max(0, bw))
    for r = y, y2 do
        b.setCursorPos(x, r)
        b.setBackgroundColor(drawBg)
        b.setTextColor(drawFg)
        b.write(r == midY and UI.center(lbl, bw) or blank)
    end
    b.setBackgroundColor(colors.black)
    UI.addHit(x, x2, y, y2, kind, val)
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
    local sigOk, _, sigLv = ctx.net.sigInfo()
    local b, w = UI.buf, UI.w
    b.setCursorPos(1, 1) b.setBackgroundColor(bg) b.setTextColor(fg) b.write(string.rep(" ", w))

    local lockLbl = " " .. ctx.tr("lock") .. " "
    local lw = UI.ulen(lockLbl)
    local canLock = showLock and (ctx.cfg.pin ~= nil) and (ctx.cfg.cloudActivated == true)
    local muted = (ctx.cfg and ctx.cfg.sfxMode == "off")
    local showVkb = (DEV.type == "tablet" and w >= 34 and ctx.vkb ~= nil)
    local kbLbl = showVkb and ((ctx.cfg.lang == "en") and " KB " or " 键盘 ") or ""
    local kbw = showVkb and UI.ulen(kbLbl) or 0
    local res = (canLock and (lw + 3) or 3) + (muted and 2 or 0) + (showVkb and (kbw + 2) or 0)

    b.setCursorPos(1, 1) b.write(UI.clip(title, w - res))

    local sx = canLock and (w - lw - 1) or (w - 1)
    if showVkb then
        local kbOn = ctx.vkb.isOpen()
        local kbx = sx - kbw - (muted and 3 or 1)
        if kbx > 6 then
            UI.btn(kbx, 1, kbLbl, kbOn and colors.yellow or colors.brown, kbOn and colors.black or colors.white, "vkb_toggle", nil)
        end
    end
    if muted and sx > 4 then
        b.setCursorPos(sx - 2, 1)
        b.setBackgroundColor(bg)
        b.setTextColor((bg == colors.gray or bg == colors.black) and colors.lightGray or fg)
        b.write("×")
    end
    b.setBackgroundColor(bg)

    b.setCursorPos(sx, 1)
    if ctx.auth.status == "active" then
        local dotCol, dotCh
        if not sigOk or sigLv == 0 then
            dotCol = (bg == colors.red) and colors.yellow or colors.red
            dotCh = "!"
        elseif sigLv == 1 then
            dotCol = colors.orange
            dotCh = "●"
        elseif sigLv == 2 then
            dotCol = colors.yellow
            dotCh = "●"
        else
            dotCol = (bg == colors.lime or bg == colors.green) and colors.white or colors.lime
            dotCh = "●"
        end
        b.setTextColor(dotCol)
        b.write(dotCh)
    else
        local dotCol = (bg == colors.cyan or bg == colors.lightBlue) and colors.blue or colors.cyan
        b.setTextColor(dotCol)
        b.write("◆")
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
    local x2, y2 = x + tw - 1, y + 2
    local isSortSel = (kind == "sys_sort_pick" and bg == colors.yellow and sbFg == colors.red)
    local isDisabled = (bg == colors.gray)
    local pressed = UI.isPressedRect(x, x2, y, y2, kind)
    if pressed then UI.pressed.customPainted = true end

    if isSortSel then
        local sBg = pressed and colors.white or colors.yellow
        for r = 0, 2 do
            b.setCursorPos(x, y + r) b.setBackgroundColor(sBg) b.write(string.rep(" ", tw))
        end
        b.setBackgroundColor(sBg)
        b.setCursorPos(x, y)     b.setTextColor(colors.black) b.write(UI.center(icon, tw))
        b.setCursorPos(x, y + 1) b.setTextColor(colors.black) b.write(UI.center(title, tw))
        b.setCursorPos(x, y + 2) b.setTextColor(colors.red)   b.write(UI.center(badgeTxt or sub, tw))
    elseif pressed then
        b.setCursorPos(x, y)
        b.setBackgroundColor(colors.white)
        b.setTextColor(isDisabled and colors.gray or colors.black)
        b.write(UI.center(icon, tw))

        b.setCursorPos(x, y + 1)
        b.setBackgroundColor(colors.yellow) b.write(" ")
        b.setBackgroundColor(colors.brown)  b.setTextColor(colors.yellow)
        b.write(UI.center(title, tw - 1))

        b.setCursorPos(x, y + 2)
        b.setBackgroundColor(colors.yellow) b.write(" ")
        b.setBackgroundColor(colors.brown)  b.setTextColor(colors.white)
        b.write(UI.center(badgeTxt or sub, tw - 1))
    else
        local topBg = isDisabled and colors.brown or bg
        local barCol = isDisabled and colors.brown or bg
        local cardBg = colors.gray
        local topIconFg = isDisabled and colors.lightGray or icFg
        local mainTitleFg = isDisabled and colors.lightGray or colors.white
        local subTextFg = colors.lightGray

        b.setCursorPos(x, y)
        b.setBackgroundColor(topBg)
        b.setTextColor(topIconFg)
        b.write(UI.center(icon, tw))

        b.setCursorPos(x, y + 1)
        b.setBackgroundColor(barCol) b.write(" ")
        b.setBackgroundColor(cardBg) b.setTextColor(mainTitleFg)
        b.write(UI.center(title, tw - 1))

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
    UI.addHit(x, x2, y, y2, kind, val)
end

return UI
