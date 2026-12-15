-- ==========================================
-- Stealth OS App: 玩家实时监控与管理 (/apps/player.lua)
-- ==========================================

local ADMIN_BTNS = {
    { id = "tp_to",   col = colors.cyan,      danger = false },
    { id = "heal",    col = colors.lime,      danger = false },
    { id = "gm_s",    col = colors.green,     danger = false },
    { id = "gm_c",    col = colors.yellow,    danger = false },
    { id = "gm_sp",   col = colors.lightBlue, danger = false },
    { id = "glow",    col = colors.purple,    danger = false },
    { id = "clr_eff", col = colors.cyan,      danger = false },
    { id = "kill",    col = colors.red,       danger = true  },
    { id = "op",      col = colors.orange,    danger = false },
    { id = "deop",    col = colors.gray,      danger = true  },
    { id = "kick",    col = colors.orange,    danger = true  },
    { id = "ban",     col = colors.red,       danger = true  }
}

local st = {
    view = "list",
    selected = nil,
    tab = "stat",
    subView = nil,
    inspectSlot = nil,
    bpSource = nil,
    bpTab = "items",
    bpInnerKey = nil,
    listPage = 1,
    invPage = 1,
    bpPage = 1,
    scroll = 0,
    confirmAct = nil,
    confirmUntil = 0,
    adminStatus = { ok = true, msg = "" },
    onlinePlayers = {},
    data = { online = false, target = "", effects = {}, inventory = { armor = {}, hotbar = {}, bag = {}, bySlot = {}, usedSlots = 0, totalCount = 0 }, wornBackpack = nil },
    bpCache = { raw = nil, parsed = nil }
}

local function fmtDim(ctx, k, fallback)
    if k == "overworld" then return ctx.tr("dim_overworld")
    elseif k == "nether" then return ctx.tr("dim_nether")
    elseif k == "end" then return ctx.tr("dim_end")
    elseif k == "custom" and fallback then return fallback end
    return ctx.tr("dim_unknown")
end

local function fmtAction(ctx, d)
    local k = d.actKey or "IDLE"
    local base = ctx.tr("ac_" .. k)
    if d.actPct ~= nil then return string.format("%s %d%%", base, d.actPct) end
    local txt = d.actItem and (base .. " " .. d.actItem) or base
    if d.actStreak then txt = string.format("%s %.1fs", txt, d.actStreak) end
    return txt
end

local function resolveBp()
    if st.tab == "bp" then return st.data.wornBackpack end
    if st.bpSource and st.bpSource.kind == "inv" and st.data.inventory then
        return st.data.inventory.bySlot[st.bpSource.slot]
    end
    return st.data.wornBackpack
end

local function renderList(ctx)
    local ui = ctx.ui
    local b, w, h = ui.buf, ui.w, ui.h
    local sigOk = ctx.net.sigInfo()
    ui.header(ctx, ctx.tr("p_title", #st.onlinePlayers), sigOk and colors.blue or colors.gray, colors.white, true)

    local tot = 1
    if not sigOk then
        b.setCursorPos(2, 4) b.setTextColor(colors.yellow) b.write(ctx.tr("p_siglost"))
    elseif #st.onlinePlayers == 0 then
        b.setCursorPos(2, 4) b.setTextColor(colors.gray) b.write(ctx.tr("p_empty"))
    else
        local top, per = 3, math.max(1, (h - 2) - 3 + 1)
        tot = math.max(1, math.ceil(#st.onlinePlayers / per))
        if st.listPage > tot then st.listPage = tot end
        if st.listPage < 1 then st.listPage = 1 end
        local s, e = (st.listPage - 1) * per + 1, math.min(#st.onlinePlayers, st.listPage * per)
        for i = s, e do
            local nm, y = st.onlinePlayers[i], top + (i - s)
            b.setCursorPos(2, y) b.setTextColor(colors.lime) b.write("> ")
            b.setTextColor(colors.white) b.write(ui.clip(nm, w - 4))
            ui.addHit(1, w, y, y, "pick_player", nm)
        end
    end

    ui.footerBar(colors.gray)
    ui.btn(1, h, " " .. ctx.tr("home") .. " ", colors.red, colors.white, "sys_go_home", nil)
    if tot > 1 then
        local pg = string.format("%d/%d", st.listPage, tot)
        ui.btn(w - 2, h, " > ", st.listPage < tot and colors.lightBlue or colors.gray, colors.black, "list_next", nil)
        b.setCursorPos(w - 3 - #pg, h) b.setBackgroundColor(colors.gray) b.setTextColor(colors.white) b.write(pg)
        ui.btn(w - 7 - #pg, h, " < ", st.listPage > 1 and colors.lightBlue or colors.gray, colors.black, "list_prev", nil)
    end
end

local function renderStat(ctx)
    local ui, d = ctx.ui, st.data
    local b, w, h, y = ui.buf, ui.w, ui.h, 2

    local hpP = math.min(1, (d.hp or 0) / math.max(1, d.maxHp or 20))
    b.setCursorPos(1, y) b.setTextColor(colors.red) b.write(ctx.tr("p_hp"))
    b.setTextColor(colors.white) b.write(string.format("%.1f/%.1f", d.hp or 0, d.maxHp or 20))
    if (d.absorption or 0) > 0 then b.setTextColor(colors.yellow) b.write(string.format(" +%.0f", d.absorption)) end
    y = y + 1 ui.bar(1, y, w, hpP, colors.red) y = y + 1

    local fP = math.min(1, (d.food or 0) / 20)
    b.setCursorPos(1, y) b.setTextColor(colors.orange) b.write(ctx.tr("p_fd"))
    b.setTextColor(colors.white) b.write(string.format("%d/20 (S:%.1f)", math.floor(d.food or 0), d.saturation or 0))
    y = y + 1 ui.bar(1, y, w, fP, fP <= 0.3 and colors.red or colors.orange) y = y + 1

    b.setCursorPos(1, y) b.setTextColor(colors.lime) b.write(ctx.tr("p_xp"))
    b.setTextColor(colors.white) b.write(string.format("Lv.%d (%.0f%%)", math.floor(d.xpLevel or 0), (d.xpProgress or 0) * 100))
    y = y + 1 ui.bar(1, y, w, d.xpProgress or 0, colors.lime) y = y + 1

    local ml = ctx.tr("p_mode")
    b.setCursorPos(1, y) b.setTextColor(colors.lightGray) b.write(ml)
    b.setTextColor(d.modeColor or colors.white) b.write(ctx.tr("gm_" .. (d.modeKey or "unknown"))) y = y + 1

    local mvl = ctx.tr("p_move")
    b.setCursorPos(1, y) b.setTextColor(colors.lightGray) b.write(mvl)
    b.setTextColor(d.stateColor or colors.white)
    b.write(ui.clip(string.format("%s %.1fm/s", ctx.tr("mv_" .. (d.stateKey or "IDLE")), d.speed or 0), w - ui.ulen(mvl))) y = y + 1

    local dl = ctx.tr("p_dim")
    b.setCursorPos(1, y) b.setTextColor(colors.lightGray) b.write(dl)
    b.setTextColor(d.dimColor or colors.white) b.write(ui.clip(fmtDim(ctx, d.dimKey, d.dimName), w - ui.ulen(dl))) y = y + 1

    local pos = d.pos or { 0, 0, 0 }
    b.setCursorPos(1, y) b.setTextColor(colors.white) b.write(ui.clip(string.format("X:%.2f Y:%.2f", pos[1], pos[2]), w)) y = y + 1
    b.setCursorPos(1, y) b.write(ui.clip(string.format("Z:%.2f", pos[3]), w)) y = y + 1

    local al = ctx.tr("p_act")
    b.setCursorPos(1, y) b.setTextColor(colors.lightGray) b.write(al)
    b.setTextColor(d.actionColor or colors.white) b.write(ui.clip(fmtAction(ctx, d), w - ui.ulen(al))) y = y + 1
    if d.actProgress ~= nil then ui.bar(1, y, w, d.actProgress, d.actProgColor or colors.yellow) y = y + 1 end

    local effs = d.effects or {}
    if y <= h - 2 then
        b.setCursorPos(1, y) b.setTextColor(colors.lightBlue) b.write(ctx.tr("p_eff", #effs))
        if #effs == 0 then b.setTextColor(colors.gray) b.write(ctx.tr("p_none")) end
        y = y + 1
        for _, ef in ipairs(effs) do
            if y > h - 1 then break end
            b.setCursorPos(1, y) b.setTextColor(colors.white)
            b.write(ui.clip(string.format(" %s %s %s", ctx.effName(ef), ef.level, ef.time), w))
            y = y + 1
        end
    end
end

local function renderInv(ctx)
    local ui = ctx.ui
    local b, w, h = ui.buf, ui.w, ui.h
    local inv = st.data.inventory or { armor = {}, hotbar = {}, bag = {}, bySlot = {}, usedSlots = 0 }
    b.setCursorPos(1, 2) b.setTextColor(colors.cyan) b.write(string.format("%d/36 ", inv.usedSlots))
    local ex = 7
    for _, eq in ipairs({ { 103, "H" }, { 102, "C" }, { 101, "L" }, { 100, "F" }, { -106, "O" } }) do
        local it = (eq[1] == -106) and inv.offhand or inv.armor[eq[1]]
        if it then ui.btn(ex, 2, " " .. eq[2] .. " ", colors.purple, colors.white, it.isBackpack and "bp_inv" or "item", eq[1]) ex = ex + 4 end
    end
    local all = {}
    for _, it in ipairs(inv.hotbar) do
        local held = (it.slot == st.data.selectedSlot)
        table.insert(all, { slot = it.slot, tag = string.format("H%d%s", it.slot + 1, held and "*" or ""), name = it.name, count = it.count, isBp = it.isBackpack, color = held and colors.yellow or (it.isBackpack and colors.cyan or colors.white) })
    end
    for _, it in ipairs(inv.bag) do
        table.insert(all, { slot = it.slot, tag = string.format("B%02d", it.slot - 8), name = it.name, count = it.count, isBp = it.isBackpack, color = it.isBackpack and colors.cyan or colors.lightGray })
    end
    local top, per = 3, math.max(1, (h - 2) - 3 + 1)
    local tot = math.max(1, math.ceil(#all / per))
    if st.invPage > tot then st.invPage = tot end
    if st.invPage < 1 then st.invPage = 1 end
    if #all == 0 then
        b.setCursorPos(2, 4) b.setTextColor(colors.gray) b.write(ctx.tr("p_inv_empty"))
    else
        local s, e = (st.invPage - 1) * per + 1, math.min(#all, st.invPage * per)
        for i = s, e do
            local it, y = all[i], top + (i - s)
            local cnt = it.count > 1 and ("x" .. it.count) or ""
            local pre = it.tag .. " "
            local txt = (#cnt > 0) and (pre .. ui.clip(it.name, w - #pre - #cnt - 1) .. " " .. cnt) or (pre .. ui.clip(it.name, w - #pre))
            b.setCursorPos(1, y) b.setTextColor(it.color) b.write(ui.clip(txt, w))
            ui.addHit(1, w, y, y, it.isBp and "bp_inv" or "item", it.slot)
        end
    end
    if tot > 1 then
        local pl, nl = " " .. ctx.tr("prev") .. " ", " " .. ctx.tr("next") .. " "
        ui.btn(1, h - 1, pl, st.invPage > 1 and colors.lightBlue or colors.gray, colors.black, "inv_prev", nil)
        local pg = string.format("%d/%d", st.invPage, tot)
        b.setCursorPos(math.floor((w - #pg) / 2) + 1, h - 1) b.setTextColor(colors.white) b.write(pg)
        ui.btn(w - ui.ulen(nl) + 1, h - 1, nl, st.invPage < tot and colors.lightBlue or colors.gray, colors.black, "inv_next", nil)
    else
        b.setCursorPos(1, h - 1) b.setTextColor(colors.gray) b.write(ui.clip(ctx.tr("p_inv_tap"), w))
    end
end

local function renderBp(ctx)
    local ui = ctx.ui
    local b, w, h = ui.buf, ui.w, ui.h
    local bpE = resolveBp()
    if not bpE then
        b.setCursorPos(2, 4) b.setTextColor(colors.gray) b.write(ctx.tr("p_bp_none"))
        if st.subView == "bp_inv" then ui.btn(1, h - 1, " " .. ctx.tr("back") .. " ", colors.red, colors.white, "back", nil) end
        return
    end
    local bp = ctx.nbt.parseBackpack(bpE, st.bpCache)
    local sn = bp.name:gsub(" Backpack$", "")
    local cap = bp.storageSlots and (bp.storageUsed .. "/" .. bp.storageSlots) or tostring(bp.storageUsed)
    b.setCursorPos(1, 2) b.setTextColor(colors.lime) b.write(ui.clip(string.format("%s %s %s", sn, bp.tier and ("T" .. bp.tier) or "", cap), w))

    if st.bpTab == "meta" then
        local ls = ctx.nbt.detailLines(bpE, w - 2, true, ui, ctx.tr)
        local mr = h - 5
        local ms = math.max(0, #ls - mr)
        if st.scroll > ms then st.scroll = ms end
        if st.scroll < 0 then st.scroll = 0 end
        for r = 0, mr - 1 do
            local dl = ls[st.scroll + r + 1]
            if not dl then break end
            b.setCursorPos(2, 3 + r) b.setTextColor(dl.color or colors.white) b.write(ui.clip(dl.text, w - 2))
        end
        ui.btn(1, h - 1, " " .. ctx.tr("bp_items") .. " ", colors.lime, colors.black, "bp_items", nil)
        if ms > 0 then
            local ul, dl = " " .. ctx.tr("up") .. " ", " " .. ctx.tr("dn") .. " "
            ui.btn(w - ui.ulen(dl) + 1, h - 1, dl, st.scroll < ms and colors.lightBlue or colors.gray, colors.black, "dn", nil)
            ui.btn(w - ui.ulen(dl) - ui.ulen(ul), h - 1, ul, st.scroll > 0 and colors.lightBlue or colors.gray, colors.black, "up", nil)
        end
        return
    end

    b.setCursorPos(1, 3) b.setTextColor(colors.lightGray)
    b.write(ui.clip(ctx.tr("tank_l") .. bp.leftTank .. ctx.tr("tank_r") .. bp.rightTank, w))
    local top, per = 4, math.max(1, (h - 2) - 4 + 1)
    local tot = math.max(1, math.ceil(#bp.items / per))
    if st.bpPage > tot then st.bpPage = tot end
    if st.bpPage < 1 then st.bpPage = 1 end
    if #bp.items == 0 then
        b.setCursorPos(2, 5) b.setTextColor(colors.gray) b.write(ctx.tr("p_bp_empty"))
    else
        local s, e = (st.bpPage - 1) * per + 1, math.min(#bp.items, st.bpPage * per)
        for i = s, e do
            local it, y = bp.items[i], top + (i - s)
            local cnt = it.count > 1 and ("x" .. it.count) or ""
            local pre = it.tag .. " "
            local txt = (#cnt > 0) and (pre .. ui.clip(it.name, w - #pre - #cnt - 1) .. " " .. cnt) or (pre .. ui.clip(it.name, w - #pre))
            b.setCursorPos(1, y) b.setTextColor(it.color) b.write(ui.clip(txt, w))
            ui.addHit(1, w, y, y, "bp_inner", it.key)
        end
    end
    local bx = 1
    if st.subView == "bp_inv" then ui.btn(bx, h - 1, " < ", colors.red, colors.white, "back", nil) bx = bx + 4 end
    ui.btn(bx, h - 1, " " .. ctx.tr("bp_meta") .. " ", colors.cyan, colors.black, "bp_meta", nil)
    if tot > 1 then
        local pg = string.format("%d/%d", st.bpPage, tot)
        ui.btn(w - 2, h - 1, " > ", st.bpPage < tot and colors.lightBlue or colors.gray, colors.black, "bp_next", nil)
        b.setCursorPos(w - 3 - #pg, h - 1) b.setTextColor(colors.white) b.write(pg)
        ui.btn(w - 7 - #pg, h - 1, " < ", st.bpPage > 1 and colors.lightBlue or colors.gray, colors.black, "bp_prev", nil)
    end
end

local function renderDetail(ctx)
    local ui = ctx.ui
    local b, w, h = ui.buf, ui.w, ui.h
    local sigOk = ctx.net.sigInfo()
    if st.confirmAct and ctx.now() > st.confirmUntil then st.confirmAct = nil end

    local bg = (not sigOk and colors.gray) or (st.data.online and colors.blue or colors.red)
    ui.header(ctx, string.format(" %s [%s]", st.selected or "?", (not sigOk and "!" or (st.data.online and ctx.tr("on") or ctx.tr("off")))), bg, colors.white, true)

    if not sigOk then
        b.setCursorPos(2, 4) b.setTextColor(colors.yellow) b.write(ctx.tr("p_siglost"))
    elseif st.tab == "adm" then
        b.setCursorPos(2, 2) b.setTextColor(colors.orange) b.write(ui.clip(ctx.tr("p_adm_hdr") .. (st.selected or "?"), w - 2))
        local bw = math.floor((w - 3) / 2)
        for idx, btn in ipairs(ADMIN_BTNS) do
            local r, c = math.floor((idx - 1) / 2), (idx - 1) % 2
            local bx, by = 2 + c * (bw + 1), 4 + r * 2
            if by <= h - 4 then
                local cf = (st.confirmAct == btn.id)
                local bbg = cf and colors.yellow or btn.col
                local bfg = (bbg == colors.yellow or bbg == colors.lime or bbg == colors.lightBlue or bbg == colors.cyan) and colors.black or colors.white
                ui.btn(bx, by, ui.center(cf and ctx.tr("p_cfm") or ctx.tr("adm_" .. btn.id), bw), bbg, bfg, "adm_btn", btn.id)
            end
        end
        local fb = {}
        ui.pushWrapped(fb, "", st.adminStatus.msg or "", st.adminStatus.ok and colors.lime or colors.red, w - 2)
        for i = 1, math.min(2, #fb) do b.setCursorPos(2, h - 3 + i) b.setTextColor(fb[i].color) b.write(ui.clip(fb[i].text, w - 2)) end
    elseif st.data.target ~= st.selected then
        b.setCursorPos(2, 4) b.setTextColor(colors.lightBlue) b.write(ui.clip(ctx.tr("p_loading") .. (st.selected or ""), w - 2))
    elseif not st.data.online then
        b.setCursorPos(2, 4) b.setTextColor(colors.red) b.write(ctx.tr("p_offline"))
        if st.data.lastPos then
            b.setCursorPos(2, 6) b.setTextColor(colors.lightGray) b.write(ui.clip(ctx.tr("p_last") .. fmtDim(ctx, st.data.lastDimKey, st.data.lastDimName), w - 2))
            b.setCursorPos(2, 7) b.write(string.format("X:%.2f Y:%.2f", st.data.lastPos[1], st.data.lastPos[2]))
            b.setCursorPos(2, 8) b.write(string.format("Z:%.2f", st.data.lastPos[3]))
        end
    elseif st.subView == "item" or st.subView == "bp_item" then
        local entry = nil
        if st.subView == "item" then entry = st.data.inventory and st.data.inventory.bySlot[st.inspectSlot]
        else local bpE = resolveBp() local bp = bpE and ctx.nbt.parseBackpack(bpE, st.bpCache) entry = bp and bp.byKey[st.bpInnerKey] end
        local ls = ctx.nbt.detailLines(entry, w - 2, false, ui, ctx.tr)
        local mr = h - 4
        local ms = math.max(0, #ls - mr)
        if st.scroll > ms then st.scroll = ms end
        if st.scroll < 0 then st.scroll = 0 end
        for r = 0, mr - 1 do
            local dl = ls[st.scroll + r + 1]
            if not dl then break end
            b.setCursorPos(2, 2 + r) b.setTextColor(dl.color or colors.white) b.write(ui.clip(dl.text, w - 2))
        end
        ui.btn(1, h - 1, " " .. ctx.tr("back") .. " ", colors.red, colors.white, "back", nil)
        if ms > 0 then
            local ul, dl = " " .. ctx.tr("up") .. " ", " " .. ctx.tr("dn") .. " "
            ui.btn(w - ui.ulen(dl) + 1, h - 1, dl, st.scroll < ms and colors.lightBlue or colors.gray, colors.black, "dn", nil)
            ui.btn(w - ui.ulen(dl) - ui.ulen(ul), h - 1, ul, st.scroll > 0 and colors.lightBlue or colors.gray, colors.black, "up", nil)
        end
    elseif st.tab == "bp" or st.subView == "bp_inv" then renderBp(ctx)
    elseif st.tab == "inv" then renderInv(ctx)
    else renderStat(ctx) end

    ui.footerBar(colors.gray)
    local bbg = (st.tab == "bp" or st.subView == "bp_inv") and colors.lime or (st.data.wornBackpack and colors.green or colors.gray)
    local bfg = (st.tab == "bp" or st.subView == "bp_inv") and colors.black or colors.white
    local tabs = {
        { " < ", colors.red, colors.white, "back_list" },
        { " " .. ctx.tr("tab_stat") .. " ", (st.tab == "stat" and not st.subView) and colors.blue or colors.gray, colors.white, "tab_stat" },
        { " " .. ctx.tr("tab_inv") .. " ",  (st.tab == "inv" or st.subView == "item") and colors.cyan or colors.gray, colors.white, "tab_inv" },
        { " " .. ctx.tr("tab_bp") .. " ",   bbg, bfg, "tab_bp" },
        { " " .. ctx.tr("tab_adm") .. " ",  (st.tab == "adm") and colors.orange or colors.gray, (st.tab == "adm") and colors.black or colors.white, "tab_adm" }
    }
    local sumW = 0
    for _, tb in ipairs(tabs) do sumW = sumW + ui.ulen(tb[1]) end
    local gap = (sumW + 4 <= w) and 1 or 0
    local tx = 1
    for _, tb in ipairs(tabs) do
        ui.btn(tx, h, tb[1], tb[2], tb[3], tb[4], nil)
        tx = tx + ui.ulen(tb[1]) + gap
    end
end

return {
    id = "player",
    version = "10.2.0",
    author = "StealthOS",
    description = function(ctx) return ctx.tr("desc_player") end,
    localOnly = true,
    order = 10,
    system = true,
    authKey = "player",
    icon = { glyph = "[O]", bg = colors.blue, iconFg = colors.white, titleFg = colors.white, subFg = colors.lightBlue },
    title = function(ctx) return ctx.tr("app_player") end,
    subtitle = function(ctx)
        local ok = ctx.net.sigInfo()
        return ok and ctx.tr("sub_online", ctx.desktopInfo.playerCount or 0) or ctx.tr("sub_off")
    end,
    serverMode = function()
        if st.view == "detail" and st.selected then return "detail", st.selected end
        return "list", nil
    end,
    onOpen = function()
        st.view, st.selected, st.subView, st.confirmAct = "list", nil, nil, nil
    end,
    onPacket = function(_, p)
        if p.type == "list" then
            st.onlinePlayers = p.players or {}
        elseif p.type == "admin_res" then
            st.adminStatus = { ok = p.ok, msg = p.msg or "" }
        elseif p.type == "detail" and st.view == "detail" and p.target == st.selected then
            local pi, pe, pw = st.data.inventory, st.data.effects, st.data.wornBackpack
            st.data = p
            if p.online and not p.hasHeavy then
                st.data.inventory, st.data.effects, st.data.wornBackpack = pi, pe, pw
            end
        end
    end,
    render = function(ctx)
        if st.view == "list" then renderList(ctx) else renderDetail(ctx) end
    end,
    onClick = function(ctx, hb)
        local k, v = hb.kind, hb.val
        if k == "list_prev" then st.listPage = math.max(1, st.listPage - 1) return true
        elseif k == "list_next" then st.listPage = st.listPage + 1 return true
        elseif k == "pick_player" then
            st.selected, st.view, st.tab, st.subView = v, "detail", "stat", nil
            st.invPage, st.bpPage, st.scroll, st.confirmAct = 1, 1, 0, nil
            st.adminStatus = { ok = true, msg = "" }
            st.data = { online = false, target = "", effects = {}, inventory = { armor = {}, hotbar = {}, bag = {}, bySlot = {}, usedSlots = 0, totalCount = 0 }, wornBackpack = nil }
            ctx.syncMode()
            return true
        elseif k == "back_list" then
            st.view, st.selected, st.subView, st.confirmAct = "list", nil, nil, nil
            ctx.syncMode()
            return true
        elseif k == "tab_stat" then st.tab, st.subView, st.scroll, st.confirmAct = "stat", nil, 0, nil return true
        elseif k == "tab_inv"  then st.tab, st.subView, st.scroll, st.confirmAct = "inv",  nil, 0, nil return true
        elseif k == "tab_bp"   then st.tab, st.subView, st.bpTab, st.bpPage, st.scroll, st.confirmAct = "bp", nil, "items", 1, 0, nil return true
        elseif k == "tab_adm"  then st.tab, st.subView, st.confirmAct = "adm", nil, nil return true
        elseif k == "adm_btn" then
            local isD = false
            for _, b in ipairs(ADMIN_BTNS) do if b.id == v then isD = b.danger break end end
            if isD and st.confirmAct ~= v then
                st.confirmAct, st.confirmUntil = v, ctx.now() + 3.0
                st.adminStatus = { ok = false, msg = ctx.tr("p_tap_cfm") }
            else
                st.confirmAct = nil st.adminStatus = { ok = true, msg = ctx.tr("busy") }
                ctx.net.send({ type = "admin", player = st.selected, action = v })
            end
            return true
        elseif k == "item" then st.subView, st.inspectSlot, st.scroll = "item", v, 0 return true
        elseif k == "bp_inv" then st.subView, st.bpSource, st.bpTab, st.bpPage, st.scroll = "bp_inv", { kind = "inv", slot = v }, "items", 1, 0 return true
        elseif k == "bp_inner" then st.subView, st.bpInnerKey, st.scroll = "bp_item", v, 0 return true
        elseif k == "bp_meta" then st.bpTab, st.scroll = "meta", 0 return true
        elseif k == "bp_items" then st.bpTab, st.bpPage = "items", 1 return true
        elseif k == "back" then
            st.subView = (st.subView == "bp_item") and ((st.tab == "bp") and nil or "bp_inv") or nil
            st.scroll = 0
            return true
        elseif k == "up" then st.scroll = math.max(0, st.scroll - 4) return true
        elseif k == "dn" then st.scroll = st.scroll + 4 return true
        elseif k == "inv_prev" then st.invPage = math.max(1, st.invPage - 1) return true
        elseif k == "inv_next" then st.invPage = st.invPage + 1 return true
        elseif k == "bp_prev" then st.bpPage = math.max(1, st.bpPage - 1) return true
        elseif k == "bp_next" then st.bpPage = st.bpPage + 1 return true end
        return false
    end,
    onScroll = function(_, dir)
        if st.view == "list" then st.listPage = math.max(1, st.listPage + dir) return true
        elseif st.subView == "item" or st.subView == "bp_item" or st.bpTab == "meta" then st.scroll = math.max(0, st.scroll + dir * 2) return true
        elseif st.tab == "inv" and not st.subView then st.invPage = math.max(1, st.invPage + dir) return true
        elseif st.tab == "bp" or st.subView == "bp_inv" then st.bpPage = math.max(1, st.bpPage + dir) return true end
        return false
    end
}
