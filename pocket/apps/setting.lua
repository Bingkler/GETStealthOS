-- ==========================================
-- Stealth OS App: 系统设置 v10.6 (/apps/setting.lua)
-- 含：本地应用临时锁、二级语言菜单、云端与本地节点绑定/解绑、系统更新与定时自动检查
-- ==========================================

local AUTO_INTERVALS = { 30, 60, 0, 15 }

local st = {
    view = "main", -- "main" | "lang" | "node" | "update"
    cfmLogoutUntil = 0,
    otaBusy = false,
    status = { ok = true, msg = "" }
}

local function nextAutoInterval(cur)
    cur = tonumber(cur)
    if cur == nil then cur = 30 end
    for i, v in ipairs(AUTO_INTERVALS) do
        if v == cur then return AUTO_INTERVALS[(i % #AUTO_INTERVALS) + 1] end
    end
    return 30
end

local function fmtInterval(ctx, mins)
    mins = tonumber(mins)
    if mins == nil then mins = 30 end
    if mins <= 0 then return ctx.tr("upd_int_off") end
    return ctx.tr("upd_int_min", mins)
end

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

    b.setCursorPos(2, 2) b.setTextColor(colors.lightGray) b.write(ctx.tr("set_cloud_acc"))
    b.setTextColor(colors.lime) b.write(ui.clip(tostring(ctx.cfg.cloudUser or "?"), w - 2 - ui.ulen(ctx.tr("set_cloud_acc"))))

    local tags = (type(ctx.cfg.cloudTags) == "table" and #ctx.cfg.cloudTags > 0) and table.concat(ctx.cfg.cloudTags, ",") or "standard"
    b.setCursorPos(2, 3) b.setTextColor(colors.cyan) b.write(ui.clip("Tags: " .. tags, w - 2))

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

    b.setCursorPos(1, h - 1) b.setTextColor(st.status.ok and colors.lime or colors.red) b.write(ui.clip(st.status.msg or "", w))

    ui.footerBar(colors.gray)
    ui.btn(1, h, " " .. ctx.tr("back") .. " ", colors.red, colors.white, "set_sub_back", nil)
    local hl = " " .. ctx.tr("home") .. " "
    ui.btn(w - ui.ulen(hl) + 1, h, hl, colors.blue, colors.white, "sys_go_home", nil)
end

local function renderUpdateMenu(ctx)
    local ui = ctx.ui
    local upd = ctx.updater
    local b, w, h = ui.buf, ui.w, ui.h
    local cardW = w - 2
    ui.header(ctx, ctx.tr("upd_title"), colors.cyan, colors.black, true)

    -- 顶部版本状态卡片
    local hasOs = (upd and upd.osUpdate ~= nil)
    local barCol = hasOs and colors.yellow or colors.lime
    for r = 2, 4 do
        b.setCursorPos(2, r) b.setBackgroundColor(barCol) b.write(" ")
        b.setBackgroundColor(colors.gray) b.write(string.rep(" ", cardW - 1))
    end
    b.setBackgroundColor(colors.gray)
    b.setCursorPos(4, 2) b.setTextColor(colors.white)
    b.write(ui.clip(ctx.tr("upd_cur_os") .. tostring(upd and upd.OS_VERSION or "10.6.0"), cardW - 3))

    b.setCursorPos(4, 3) b.setTextColor(hasOs and colors.yellow or colors.lime)
    local latestTxt = hasOs and ctx.tr("upd_os_avail", upd.osUpdate.version) or ctx.tr("upd_os_latest")
    b.write(ui.clip(ctx.tr("upd_cld_os") .. latestTxt, cardW - 3))

    local appCnt = (upd and upd.appUpdateCount) or 0
    b.setCursorPos(4, 4) b.setTextColor(appCnt > 0 and colors.yellow or colors.lightGray)
    b.write(ui.clip(ctx.tr("upd_app_cnt", appCnt), cardW - 3))
    b.setBackgroundColor(colors.black)

    -- 定时自动检查频率切换按钮
    local autoLbl = ctx.tr("upd_auto_lbl") .. fmtInterval(ctx, ctx.cfg.autoUpdateMin)
    ui.btn(2, 6, ui.center(autoLbl, cardW), colors.lightBlue, colors.black, "upd_cycle_auto", nil)

    -- 立即检查更新按钮
    ui.btn(2, 8, ui.center(ctx.tr("upd_check_now"), cardW), colors.blue, colors.white, "upd_check_now", nil)

    -- 系统 OTA 升级按钮
    if hasOs then
        ui.btn(2, 10, ui.center(ctx.tr("upd_ota_now", upd.osUpdate.version), cardW), colors.lime, colors.black, "upd_ota_run", nil)
    else
        ui.btn(2, 10, ui.center(ctx.tr("upd_ota_reinstall"), cardW), colors.gray, colors.white, "upd_ota_run", nil)
    end

    -- 若商店有应用可更新，给一键直达按钮
    if appCnt > 0 then
        ui.btn(2, 12, ui.center(ctx.tr("upd_open_store"), cardW), colors.yellow, colors.black, "upd_go_store", nil)
    end

    local msg = (st.status.msg ~= "" and st.status.msg) or (upd and upd.lastStatus) or ""
    local fb = {}
    ui.pushWrapped(fb, "", msg, st.status.ok and colors.lime or colors.red, cardW)
    for i = 1, math.min(2, #fb) do
        b.setCursorPos(2, 13 + i) b.setTextColor(fb[i].color) b.write(ui.clip(fb[i].text, cardW))
    end

    if w >= 34 then
        b.setCursorPos(1, 17) b.setTextColor(colors.cyan)
        b.write(ui.center(ctx.tr("credit_full"), w))
    else
        b.setCursorPos(1, 16) b.setTextColor(colors.cyan)
        b.write(ui.center(ctx.tr("credit_en"), w))
        local csub = ctx.tr("credit_sub")
        if csub ~= "" then
            b.setCursorPos(1, 17) b.setTextColor(colors.yellow)
            b.write(ui.center(csub, w))
        end
    end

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

    ui.btn(2, 10, ui.center(ctx.tr("set_lang_btn", ctx.tr("lang_cur")), w - 2), colors.yellow,    colors.black, "set_open_lang", nil)
    ui.btn(2, 12, ui.center(ctx.tr("set_node_btn"), w - 2),                     colors.lightBlue, colors.black, "set_open_node", nil)

    local hasOsUpd = (ctx.updater and ctx.updater.osUpdate ~= nil)
    ui.btn(2, 14, ui.center(ctx.tr(hasOsUpd and "set_upd_new_btn" or "set_upd_btn"), w - 2),
        hasOsUpd and colors.lime or colors.blue, hasOsUpd and colors.black or colors.white, "set_open_upd", nil)

    local bw = math.floor((w - 3) / 2)
    ui.btn(2,      16, ui.center(ctx.tr("set_chg_pin"), bw), colors.orange, colors.black, "set_chg_pin", nil)
    ui.btn(3 + bw, 16, ui.center(ctx.tr("open"),        bw), colors.gray,   colors.white, "set_unlock_all", nil)

    if st.status.msg ~= "" then
        local fb = {}
        ui.pushWrapped(fb, "", st.status.msg, st.status.ok and colors.lime or colors.red, w - 2)
        for i = 1, math.min(2, #fb) do
            b.setCursorPos(2, 17 + i) b.setTextColor(fb[i].color) b.write(ui.clip(fb[i].text, w - 2))
        end
    else
        if w >= 34 then
            b.setCursorPos(1, 18) b.setTextColor(colors.cyan)
            b.write(ui.center(ctx.tr("credit_full"), w))
        else
            b.setCursorPos(1, 18) b.setTextColor(colors.cyan)
            b.write(ui.center(ctx.tr("credit_en"), w))
            local csub = ctx.tr("credit_sub")
            if csub ~= "" then
                b.setCursorPos(1, 19) b.setTextColor(colors.yellow)
                b.write(ui.center(csub, w))
            end
        end
    end

    ui.footerBar(colors.gray)
    local hl = " " .. ctx.tr("home") .. " "
    ui.btn(1, h, hl, colors.red, colors.white, "sys_go_home", nil)
    local crBar = (w >= 34) and ctx.tr("credit_full") or "By Bingkler"
    local crX = w - ui.ulen(crBar)
    if crX > ui.ulen(hl) + 1 then
        b.setCursorPos(crX, h) b.setBackgroundColor(colors.gray) b.setTextColor(colors.white)
        b.write(crBar)
        b.setBackgroundColor(colors.black)
    end
end

return {
    id = "setting",
    version = "10.6.0",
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
        st.otaBusy = false
        st.status = { ok = true, msg = "" }
    end,
    render = function(ctx)
        if st.view == "lang" then renderLangMenu(ctx)
        elseif st.view == "node" then renderNodeMenu(ctx)
        elseif st.view == "update" then renderUpdateMenu(ctx)
        else renderMain(ctx) end
    end,
    onClick = function(ctx, hb)
        if st.otaBusy then return false end
        local k, v = hb.kind, hb.val
        if k == "set_open_lang" then st.view = "lang" return true
        elseif k == "set_open_node" then st.view = "node" st.cfmLogoutUntil = 0 st.status = { ok = true, msg = "" } return true
        elseif k == "set_open_upd" then
            st.view = "update"
            st.status = { ok = true, msg = "" }
            if ctx.updater and ctx.updater.lastCheckAt == 0 then
                ctx.updater.checkNowSync(ctx)
            end
            return true
        elseif k == "set_sub_back" then st.view = "main" st.status = { ok = true, msg = "" } return true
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
        elseif k == "upd_cycle_auto" then
            ctx.cfg.autoUpdateMin = nextAutoInterval(ctx.cfg.autoUpdateMin)
            ctx.saveCfg()
            if ctx.updater then ctx.updater.scheduleNext(ctx) end
            st.status = { ok = true, msg = ctx.tr("upd_auto_lbl") .. fmtInterval(ctx, ctx.cfg.autoUpdateMin) }
            return true
        elseif k == "upd_check_now" then
            if ctx.updater then
                local ok, msg = ctx.updater.checkNowSync(ctx)
                st.status = { ok = ok, msg = msg }
            end
            return true
        elseif k == "upd_go_store" then
            ctx.openApp("store")
            return true
        elseif k == "upd_ota_run" then
            if not ctx.updater then return false end
            st.otaBusy = true
            local ok, res = ctx.updater.applyOsUpdate(ctx, function(stepMsg)
                st.status = { ok = true, msg = stepMsg }
                ctx.redraw()
            end)
            st.otaBusy = false
            if ok then
                st.status = { ok = true, msg = ctx.tr("upd_ota_done") }
                ctx.redraw()
                sleep(1.5)
                os.reboot()
            else
                st.status = { ok = false, msg = tostring(res) }
            end
            return true
        end
        return false
    end
}
