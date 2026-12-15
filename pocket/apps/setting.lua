-- ==========================================
-- Stealth OS App: 系统设置 v10.0 (/apps/setting.lua)
-- 支持纯云端模式与本地节点模式：应用锁、二级语言菜单、云端账号与本地节点绑定/解绑
-- ==========================================

local st = {
    view = "main", -- "main" | "lang" | "node"
    cfmLogoutUntil = 0,
    status = { ok = true, msg = "" }
}

local function renderLangMenu(ctx)
    local ui = ctx.ui
    local b, w, h = ui.buf, ui.w, ui.h
    ui.header(ctx, ctx.tr("lang_title"), colors.cyan, colors.black, true)
    b.setCursorPos(1, 3) b.setTextColor(colors.lightGray) b.write(ui.center(ctx.tr("lang_sub"), w))

    local bw = w - 4
    for i, lg in ipairs(ctx.lang.LIST) do
        local active = (ctx.cfg.lang == lg.id)
        local lbl = active and ("[*] " .. lg.name) or lg.name
        ui.btn(3, 6 + (i - 1) * 3, ui.center(lbl, bw), active and colors.lime or colors.gray, active and colors.black or colors.white, "set_lang", lg.id)
    end

    b.setCursorPos(1, 16) b.setTextColor(colors.lightBlue)
    b.write(ui.center(ctx.tr("lang_synced"), w))

    ui.footerBar(colors.gray)
    ui.btn(1, h, " " .. ctx.tr("back") .. " ", colors.red, colors.white, "set_sub_back", nil)
    local hl = " " .. ctx.tr("home") .. " "
    ui.btn(w - ui.ulen(hl) + 1, h, hl, colors.blue, colors.white, "sys_go_home", nil)
end

local function renderNodeMenu(ctx)
    local ui = ctx.ui
    local b, w, h = ui.buf, ui.w, ui.h
    ui.header(ctx, ctx.tr("set_node_t"), colors.cyan, colors.black, true)

    -- 云端账号信息
    b.setCursorPos(2, 2) b.setTextColor(colors.lightGray) b.write(ctx.tr("set_cloud_acc"))
    b.setTextColor(colors.lime) b.write(ui.clip(tostring(ctx.cfg.cloudUser or "?"), w - 2 - ui.ulen(ctx.tr("set_cloud_acc"))))

    local tags = (type(ctx.cfg.cloudTags) == "table" and #ctx.cfg.cloudTags > 0) and table.concat(ctx.cfg.cloudTags, ",") or "standard"
    b.setCursorPos(2, 3) b.setTextColor(colors.cyan) b.write(ui.clip("Tags: " .. tags, w - 2))

    -- 本地节点信息
    b.setCursorPos(2, 5) b.setTextColor(colors.lightGray) b.write(ctx.tr("set_node_stat"))
    if ctx.auth.status == "active" then
        b.setTextColor(colors.lime) b.write(ui.clip(tostring(ctx.auth.serverName or ctx.cfg.localServerName or "Online"), w - 9))
        b.setCursorPos(2, 6) b.setTextColor(colors.yellow)
        b.write(ui.clip(ctx.tr("owner_lbl") .. tostring(ctx.auth.owner or "?") .. (ctx.auth.isMaster and " [M]" or ""), w - 2))
    elseif ctx.auth.status == "pending" then
        b.setTextColor(colors.orange) b.write(ctx.tr("st_pending"))
        b.setCursorPos(2, 6) b.setTextColor(colors.lightGray) b.write(ui.clip(ctx.tr("loc_adm") .. tostring(ctx.auth.adminMcId or "?"), w - 2))
    else
        b.setTextColor(colors.gray) b.write(ctx.tr("set_node_none"))
    end

    ui.btn(2, 8, ui.center(ctx.tr("set_scan_node"), w - 2), colors.lime, colors.black, "node_scan", nil)

    local y = 10
    if ctx.auth.status == "active" then
        ui.btn(2, y, ui.center(ctx.tr("set_chg_own"), w - 2), colors.lightBlue, colors.black, "set_chg_owner", nil)
        y = y + 2
        ui.btn(2, y, ui.center(ctx.tr("set_unbind_node"), w - 2), colors.orange, colors.black, "node_unbind", nil)
        y = y + 2
    end

    local cfm = ctx.now() <= st.cfmLogoutUntil
    ui.btn(2, y, ui.center(ctx.tr(cfm and "set_cfm_logout" or "set_logout_cld"), w - 2),
        cfm and colors.yellow or colors.red, cfm and colors.black or colors.white, "node_logout", nil)

    b.setCursorPos(1, h - 2) b.setTextColor(colors.gray) b.write(ui.center(ctx.tr("set_ota_hint"), w))
    b.setCursorPos(1, h - 1) b.setTextColor(st.status.ok and colors.lime or colors.red) b.write(ui.clip(st.status.msg or "", w))

    ui.footerBar(colors.gray)
    ui.btn(1, h, " " .. ctx.tr("back") .. " ", colors.red, colors.white, "set_sub_back", nil)
    local hl = " " .. ctx.tr("home") .. " "
    ui.btn(w - ui.ulen(hl) + 1, h, hl, colors.blue, colors.white, "sys_go_home", nil)
end

local function renderMain(ctx)
    local ui = ctx.ui
    local b, w, h = ui.buf, ui.w, ui.h
    ui.header(ctx, ctx.tr("set_title"), colors.cyan, colors.black, true)

    b.setCursorPos(2, 2) b.setTextColor(colors.lightGray) b.write(ctx.tr("set_cloud_acc"))
    b.setTextColor(colors.yellow) b.write(ui.clip(tostring(ctx.cfg.cloudUser or "?"), w - 9))

    b.setCursorPos(2, 3) b.setTextColor(colors.yellow) b.write(ui.clip(ctx.tr("set_applock"), w - 2))
    for idx, aid in ipairs(ctx.CORE_APPS) do
        local y = 3 + idx
        local app = ctx.apps.get(aid)
        local allowed = ctx.apps.canAccess(ctx, app)
        local locked = (ctx.cfg.locks[aid] == true)
        local lbl = not allowed and (" " .. ctx.tr("off") .. " ") or (locked and (" " .. ctx.tr("lock") .. " ") or (" " .. ctx.tr("open") .. " "))
        local bg = not allowed and colors.gray or (locked and colors.red or colors.lime)
        local fg = not allowed and colors.black or (locked and colors.white or colors.black)
        local lw = ui.ulen(lbl)
        b.setCursorPos(2, y) b.setTextColor(allowed and colors.white or colors.gray) b.write(ui.clip(ctx.tr("app_" .. aid), w - lw - 3))
        b.setCursorPos(w - lw + 1, y) b.setBackgroundColor(bg) b.setTextColor(fg) b.write(lbl)
        b.setBackgroundColor(colors.black)
        if allowed then ui.addHit(1, w, y, y, "set_lock", aid) end
    end

    ui.btn(2, 10, ui.center(ctx.tr("set_lang_btn", ctx.tr("lang_cur")), w - 2), colors.yellow, colors.black, "set_open_lang", nil)
    ui.btn(2, 12, ui.center(ctx.tr("set_node_btn"), w - 2), colors.lightBlue, colors.black, "set_open_node", nil)

    local bw = math.floor((w - 3) / 2)
    ui.btn(2,      14, ui.center(ctx.tr("set_chg_pin"), bw), colors.orange, colors.black, "set_chg_pin", nil)
    ui.btn(3 + bw, 14, ui.center(ctx.tr("open"),        bw), colors.blue,   colors.white, "set_unlock_all", nil)

    if ctx.auth.status == "active" and ctx.auth.isMaster then
        local pc = ctx.desktopInfo.pendingCount or 0
        local dl = pc > 0 and ctx.tr("set_pend_dev", pc) or ctx.tr("set_mng_dev")
        ui.btn(2, 16, ui.center(dl, w - 2), pc > 0 and colors.yellow or colors.purple, pc > 0 and colors.black or colors.white, "open_devices", nil)
    end

    local fb = {}
    ui.pushWrapped(fb, "", st.status.msg ~= "" and st.status.msg or ctx.tr("set_hint"), st.status.ok and colors.lime or colors.red, w - 2)
    for i = 1, math.min(2, #fb) do b.setCursorPos(2, 17 + i) b.setTextColor(fb[i].color) b.write(ui.clip(fb[i].text, w - 2)) end

    ui.footerBar(colors.gray)
    ui.btn(1, h, " " .. ctx.tr("home") .. " ", colors.red, colors.white, "sys_go_home", nil)
end

return {
    id = "setting",
    version = "10.2.0",
    author = "StealthOS",
    description = function(ctx) return ctx.tr("desc_setting") end,
    order = 50,
    system = true,
    localOnly = false,
    authKey = nil,
    icon = { glyph = "{*}", bg = colors.cyan, iconFg = colors.white, titleFg = colors.black, subFg = colors.white },
    title = function(ctx) return ctx.tr("app_setting") end,
    subtitle = function(ctx) return ctx.tr("sub_set") end,
    serverMode = function() return "desktop", nil end,
    setFeedback = function(ok, msg) st.status = { ok = ok, msg = msg or "" } end,
    onOpen = function()
        st.view = "main"
        st.cfmLogoutUntil = 0
        st.status = { ok = true, msg = "" }
    end,
    render = function(ctx)
        if st.view == "lang" then renderLangMenu(ctx)
        elseif st.view == "node" then renderNodeMenu(ctx)
        else renderMain(ctx) end
    end,
    onClick = function(ctx, hb)
        local k, v = hb.kind, hb.val
        if k == "set_open_lang" then st.view = "lang" return true
        elseif k == "set_open_node" then st.view = "node" st.cfmLogoutUntil = 0 st.status = { ok = true, msg = "" } return true
        elseif k == "set_sub_back" then st.view = "main" return true
        elseif k == "set_lang" then
            ctx.cfg.lang = v
            ctx.saveCfg()
            if ctx.auth.status == "active" then ctx.net.send({ type = "set_lang" }) end
            st.status = { ok = true, msg = "" }
            return true
        elseif k == "set_lock" then
            ctx.cfg.locks[v] = not (ctx.cfg.locks[v] == true)
            ctx.saveCfg()
            st.status = { ok = true, msg = ctx.tr("app_" .. v) .. " -> " .. ctx.tr(ctx.cfg.locks[v] and "lock" or "open") }
            return true
        elseif k == "set_unlock_all" then
            for _, aid in ipairs(ctx.CORE_APPS) do ctx.cfg.locks[aid] = false end
            ctx.saveCfg()
            st.status = { ok = true, msg = ctx.tr("set_all_open") }
            return true
        elseif k == "set_chg_pin" then ctx.startChangePin() return true
        elseif k == "set_chg_owner" then ctx.startChangeOwner() return true
        elseif k == "open_devices" then ctx.openApp("devices") return true
        elseif k == "node_scan" then ctx.startLocalProbe(true) return true
        elseif k == "node_unbind" then
            ctx.unbindLocal()
            st.status = { ok = true, msg = ctx.tr("set_unbound_ok") }
            return true
        elseif k == "node_logout" then
            if ctx.now() > st.cfmLogoutUntil then
                st.cfmLogoutUntil = ctx.now() + 3.0
                st.status = { ok = false, msg = ctx.tr("p_tap_cfm") }
            else
                st.cfmLogoutUntil = 0
                ctx.logoutCloud()
            end
            return true
        end
        return false
    end
}
