-- ==========================================
-- Stealth OS v11.2.0 系统级触控虚拟键盘 (/sys/vkb.lua)
-- 特性：
--   1. 全系统任意应用均可呼出（顶栏 [键盘]/[KB] 一键开关，专为平板外接大屏免实体键盘输入打造）
--   2. 支持 大写/小写英文字母、数字、常用符号、股票快捷后缀 (.US/.HK/.SH/.SZ)、退格/回车/空格/Tab
--   3. 自适应任意屏幕宽度（41 列大字屏与 82+ 列高分屏均清晰对齐），完整支持按压反馈与音效
-- ==========================================

local VKB = {
    open = false,
    mode = "abc",   -- "abc" | "sym"
    shift = true,
    capsLock = true
}

local ROWS_ABC = {
    { "1", "2", "3", "4", "5", "6", "7", "8", "9", "0" },
    { "Q", "W", "E", "R", "T", "Y", "U", "I", "O", "P" },
    { "A", "S", "D", "F", "G", "H", "J", "K", "L", "-" },
    { "Z", "X", "C", "V", "B", "N", "M", ".", "_", "/" }
}

local ROWS_SYM = {
    { "1", "2", "3", "4", "5", "6", "7", "8", "9", "0" },
    { "!", "@", "#", "$", "%", "^", "&", "*", "(", ")" },
    { "-", "_", "=", "+", "[", "]", ";", ":", "'", '"' },
    { ",", ".", "/", "?", "\\", "|", "~", "`", "<", ">" }
}

function VKB.toggle() VKB.open = not VKB.open return VKB.open end
function VKB.show() VKB.open = true end
function VKB.hide() VKB.open = false end
function VKB.isOpen() return VKB.open == true end

function VKB.render(ctx)
    if not VKB.open then return end
    local ui = ctx.ui
    local b, w, h = ui.buf, ui.w, ui.h
    if h < 12 or w < 24 then return end

    local panelH = 6
    local topY = h - panelH + 1

    for r = topY, h do
        b.setCursorPos(1, r)
        b.setBackgroundColor(r == topY and colors.brown or colors.black)
        b.write(string.rep(" ", w))
    end
    b.setBackgroundColor(colors.black)

    local isSym = (VKB.mode == "sym")
    local isEn = (ctx.cfg and ctx.cfg.lang == "en")
    local mLbl  = isSym and " ABC " or (isEn and " SYM " or " 符号 ")
    local sLbl  = VKB.shift and (isEn and " CAPS " or " 大写 ") or (isEn and " low " or " 小写 ")
    local hLbl  = isEn and " HIDE " or " ▼收起 "
    local bsLbl = isEn and " <- " or " 退格 "
    local x = 1
    ui.btn(x, topY, mLbl, colors.purple, colors.white, "vkb_mode", nil)
    x = x + ui.ulen(mLbl) + 1
    if not isSym then
        ui.btn(x, topY, sLbl, VKB.shift and colors.yellow or colors.gray, VKB.shift and colors.black or colors.white, "vkb_shift", nil)
        x = x + ui.ulen(sLbl) + 1
    end
    local rightStart = w - ui.ulen(hLbl) - ui.ulen(bsLbl) - 1
    local quick = isSym and { "@qq.com", "@gmail.com", ".com" } or { ".US", ".HK", ".SH", ".SZ" }
    for _, q in ipairs(quick) do
        local ql = " " .. q .. " "
        local qw = ui.ulen(ql)
        if x + qw < rightStart then
            ui.btn(x, topY, ql, colors.gray, colors.cyan, "vkb_str", q)
            x = x + qw + 1
        end
    end
    ui.btn(w - ui.ulen(hLbl) - ui.ulen(bsLbl), topY, bsLbl, colors.red, colors.white, "vkb_key", keys.backspace)
    ui.btn(w - ui.ulen(hLbl) + 1, topY, hLbl, colors.orange, colors.black, "vkb_close", nil)

    local rows = isSym and ROWS_SYM or ROWS_ABC
    local kw = math.max(2, math.floor((w - 11) / 10))
    local gap = (kw * 10 + 9 <= w - 2) and 1 or 0
    local totW = kw * 10 + gap * 9
    local sx = math.floor((w - totW) / 2) + 1

    for rIdx, row in ipairs(rows) do
        local ky = topY + rIdx
        for cIdx, rawCh in ipairs(row) do
            local ch = rawCh
            if not isSym and not VKB.shift and ch:match("^[A-Z]$") then
                ch = string.lower(ch)
            end
            local kx = sx + (cIdx - 1) * (kw + gap)
            local bg = (rIdx == 1) and colors.brown or colors.gray
            local fg = (rIdx == 1) and colors.cyan or colors.white
            ui.btn(kx, ky, ui.center(ch, kw), bg, fg, "vkb_ch", ch)
        end
    end

    local tabLbl = " TAB "
    local entLbl = isEn and " ENTER " or " 回车 "
    local tw, ew = ui.ulen(tabLbl), ui.ulen(entLbl)
    ui.btn(1, h, tabLbl, colors.gray, colors.lightGray, "vkb_key", keys.tab)
    local spX = tw + 2
    local spW = math.max(6, (w - ew) - spX)
    ui.btn(spX, h, ui.center("SPACE", spW), colors.brown, colors.white, "vkb_ch", " ")
    ui.btn(w - ew + 1, h, entLbl, colors.lime, colors.black, "vkb_key", keys.enter)
end

function VKB.handleHit(hb)
    if not hb or type(hb.kind) ~= "string" then return false end
    local k, v = hb.kind, hb.val
    if k == "vkb_toggle" then VKB.toggle() return true, "ui", nil
    elseif k == "vkb_close" then VKB.hide() return true, "ui", nil
    elseif k == "vkb_mode" then VKB.mode = (VKB.mode == "abc") and "sym" or "abc" return true, "ui", nil
    elseif k == "vkb_shift" then VKB.shift = not VKB.shift return true, "ui", nil
    elseif k == "vkb_ch" then return true, "char", tostring(v or "")
    elseif k == "vkb_str" then return true, "paste", tostring(v or "")
    elseif k == "vkb_key" then return true, "key", v end
    return false
end

return VKB
