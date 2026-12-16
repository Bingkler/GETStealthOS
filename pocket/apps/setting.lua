-- ==========================================
-- Stealth OS App: 系统设置 v11.1 (/apps/setting.lua)
-- 含：应用锁、三语菜单、云端账号与本地节点、云端数据备份（天气/汇率/股市/备忘录）、系统更新
-- ==========================================

local AUTO_INTERVALS = { 30, 60, 0, 15 }
local OFFICIAL_API   = "https://api.stealthos.tech"

-- 严格限定允许跨服云端备份的 4 款应用（位置标记 waypoints 仅限单服，不列入备份）
local BACKUP_SPECS = {
    { id = "weather",  file = "stealth_weather_v1.dat",  lbl = "bk_weather",  col = colors.lightBlue },
    { id = "fx",       file = "stealth_fx_v1.dat",       lbl = "bk_fx",       col = colors.lime },
    { id = "stocks",   file = "stealth_stocks_v1.dat",   lbl = "bk_stocks",   col = colors.red },
    { id = "notes",    file = "stealth_notes_v1.dat",    lbl = "bk_notes",    col = colors.yellow },
    { id = "calendar", file = "stealth_calendar_v1.dat", lbl = "bk_calendar", col = colors.magenta }
}

local st = {
    view = "main", -- "main" | "lang" | "node" | "backup" | "update"
    cfmLogoutUntil = 0,
    cfmRestoreUntil = 0,
    otaBusy = false,
    cloudBackups = {}, -- [appId] = { bytes, updated_at }
    bkLoaded = false,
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

local function readLocalDat(path)
    if not fs.exists(path) then return nil end
    local f = fs.open(path, "r")
    if not f then return nil end
    local raw = f.readAll()
    f.close()
    if type(raw) ~= "string" or raw == "" then return nil end
    local ok, tbl = pcall(textutils.unserialize, raw)
    if ok and type(tbl) == "table" then return tbl end
    return nil
end

local function writeLocalDat(path, tbl)
    local f = fs.open(path, "w")
    if not f then return false end
    f.write(textutils.serialize(tbl))
    f.close()
    return true
end

local function authHeader(ctx)
    local tok = ctx.cfg.cloudToken
    if type(tok) ~= "string" or tok == "" then return nil end
    return { Authorization = "Bearer " .. tok }
end

local function checkBackupStatus(ctx)
    local hdr = authHeader(ctx)
    if not hdr then st.status = { ok = false, msg = ctx.tr("bk_no_tok") } return end
    if not ctx.net.httpEnabled() then st.status = { ok = false, msg = ctx.tr("st_no_http") } return end
    st.status = { ok = true, msg = ctx.tr("bk_ing_chk") }
    ctx.redraw()

    local ok, _, data = ctx.net.httpGetJson(OFFICIAL_API .. "/sync/status", hdr)
    if ok and type(data) == "table" and type(data.backups) == "table" then
        st.cloudBackups = data.backups
        st.bkLoaded = true
        st.status = { ok = true, msg = "" }
    else
        st.status = { ok = false, msg = tostring(data) }
    end
end

local function runCloudBackup(ctx)
    local hdr = authHeader(ctx)
    if not hdr then st.status = { ok = false, msg = ctx.tr("bk_no_tok") } return end
    if not ctx.net.httpEnabled() then st.status = { ok = false, msg = ctx.tr("st_no_http") } return end

    local items, cnt = {}, 0
    for _, sp in ipairs(BACKUP_SPECS) do
        local data = readLocalDat(sp.file)
        if data then
            items[sp.id] = data
            cnt = cnt + 1
        end
    end
    if cnt == 0 then
        st.status = { ok = false, msg = ctx.tr("bk_up_empty") }
        return
    end

    st.status = { ok = true, msg = ctx.tr("bk_ing_up") }
    ctx.redraw()

    local ok, _, res = ctx.net.httpPostJson(OFFICIAL_API .. "/sync/backup", { items = items }, hdr)
    if ok and type(res) == "table" then
        local savedCnt = (type(res.saved) == "table" and #res.saved) or cnt
        for _, sp in ipairs(BACKUP_SPECS) do
            if items[sp.id] then
                st.cloudBackups[sp.id] = { bytes = 1, updated_at = tonumber(res.updated_at) or 1 }
            end
        end
        st.bkLoaded = true
        if ctx.playSfx then ctx.playSfx("ok") end
        st.status = { ok = true, msg = ctx.tr("bk_up_ok", savedCnt) }
    else
        st.status = { ok = false, msg = tostring(res) }
    end
end

local function runCloudRestore(ctx)
    local hdr = authHeader(ctx)
    if not hdr then st.status = { ok = false, msg = ctx.tr("bk_no_tok") } return end
    if not ctx.net.httpEnabled() then st.status = { ok = false, msg = ctx.tr("st_no_http") } return end

    st.status = { ok = true, msg = ctx.tr("bk_ing_dn") }
    ctx.redraw()

    local ok, _, res = ctx.net.httpGetJson(OFFICIAL_API .. "/sync/restore", hdr)
    if not ok or type(res) ~= "table" or type(res.backups) ~= "table" then
        st.status = { ok = false, msg = tostring(res) }
        return
    end

    local restored = 0
    for _, sp in ipairs(BACKUP_SPECS) do
        local entry = res.backups[sp.id]
        if type(entry) == "table" and type(entry.data) == "table" then
            if writeLocalDat(sp.file, entry.data) then
                restored = restored + 1
                st.cloudBackups[sp.id] = { bytes = 1, updated_at = tonumber(entry.updated_at) or 1 }
            end
        end
    end

    if restored == 0 then
        st.status = { ok = false, msg = ctx.tr("bk_dn_empty") }
        return
    end

    -- 重载其他应用以立刻生效已恢复的本地数据文件（无需重启）
    ctx.apps.reloadAll("setting")
    st.bkLoaded = true
    if ctx.playSfx then ctx.playSfx("ok") end
    st.status = { ok = true, msg = ctx.tr("bk_dn_ok", restored) }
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
    local cardW = w - 2
    ui.header(ctx, ctx.tr("set_node_t"), colors.cyan, colors.black, true)

    b.setCursorPos(2, 2) b.setTextColor(colors.lightGray) b.write(ctx.tr("set_cloud_acc"))
    b.setTextColor(colors.lime) b.write(ui.clip(tostring(ctx.cfg.cloudUser or "?"), cardW - ui.ulen(ctx.tr("set_cloud_acc"))))

    local tags = (type(ctx.cfg.cloudTags) == "table" and #ctx.cfg.cloudTags > 0) and table.concat(ctx.cfg.cloudTags, ",") or "standard"
    b.setCursorPos(2, 3) b.setTextColor(colors.cyan) b.write(ui.clip("Tags: " .. tags, cardW))

    b.setCursorPos(2, 5) b.setTextColor(colors.lightGray) b.write(ctx.tr("set_node_stat"))
    if ctx.auth.status == "active" then
        b.setTextColor(colors.lime) b.write(ui.clip(tostring(ctx.auth.serverName or ctx.cfg.localServerName or "Online"), w - 9))
        b.setCursorPos(2, 6) b.setTextColor(colors.yellow)
        b.write(ui.clip(ctx.tr("owner_lbl") .. tostring(ctx.auth.owner or "?") .. (ctx.auth.isMaster and " [M]" or ""), cardW))
    elseif ctx.auth.status == "pending" then
        b.setTextColor(colors.orange) b.write(ctx.tr("st_pending"))
        b.setCursorPos(2, 6) b.setTextColor(colors.lightGray) b.write(ui.clip(ctx.tr("loc_adm") .. tostring(ctx.auth.adminMcId or "?"), cardW))
    else
        b.setTextColor(colors.gray) b.write(ctx.tr("set_node_none"))
    end

    local isTab = (ctx.device and ctx.device.type == "tablet")
    if isTab and ctx.cfg.pairedPocketCid then
        b.setCursorPos(2, 4) b.setTextColor(colors.yellow)
        b.write(ui.clip(ctx.tr("tab_paired_lbl", ctx.cfg.pairedPocketCid), cardW))
    end

    local bwL = math.floor((cardW - 1) / 2)
    local bwR = cardW - bwL - 1
    local y = 8
    if isTab then
        ui.btn(2,           y, ui.center(ctx.tr("set_bk_btn"),    bwL), colors.cyan, colors.black, "set_open_bk", nil)
        ui.btn(2 + bwL + 1, y, ui.center(ctx.tr("set_scan_node"), bwR), colors.lime, colors.black, "node_scan",   nil)
        y = y + 2
    else
        ui.btn(2, 8,  ui.center(ctx.tr("set_bk_btn"),    cardW), colors.cyan, colors.black, "set_open_bk", nil)
        ui.btn(2, 10, ui.center(ctx.tr("set_scan_node"), cardW), colors.lime, colors.black, "node_scan",   nil)
        y = 12
    end

    if ctx.auth.status == "active" then
        if isTab then
            ui.btn(2, y, ui.center(ctx.tr("set_unbind_node"), cardW), colors.orange, colors.black, "node_unbind", nil)
        else
            ui.btn(2,           y, ui.center(ctx.tr("set_chg_own"),     bwL), colors.lightBlue, colors.black, "set_chg_owner", nil)
            ui.btn(2 + bwL + 1, y, ui.center(ctx.tr("set_unbind_node"), bwR), colors.orange,    colors.black, "node_unbind",   nil)
        end
        y = y + 2
    end
    if isTab then
        local isMon = (ctx.ui.monSide ~= nil)
        local scPref = ctx.cfg.scalePref or "auto"
        local scTxt = (scPref == "auto") and ctx.tr("tab_scale_auto") or (tostring(scPref) .. "x")
        ui.btn(2,           y, ui.center(ctx.tr(isMon and "tab_disp_mon" or "tab_disp_pc"), bwL), colors.blue,   colors.white, "tab_toggle_disp", nil)
        ui.btn(2 + bwL + 1, y, ui.center(ctx.tr("tab_scale_lbl", scTxt), bwR),                    colors.purple, colors.white, "tab_cycle_scale", nil)
        y = y + 2

        local hasWall = (type(ctx.cfg.wall) == "table" and ctx.cfg.wall.tl ~= nil)
        if hasWall then
            local cw = math.max(6, ui.ulen(ctx.tr("tab_wall_clr")) + 2)
            ui.btn(2,          y, ui.center(ctx.tr("tab_wall_ok"),  cardW - cw - 1), colors.lime, colors.black, "tab_wall_wiz", nil)
            ui.btn(w - cw,     y, ui.center(ctx.tr("tab_wall_clr"), cw),             colors.red,  colors.white, "tab_wall_clr", nil)
        else
            ui.btn(2, y, ui.center(ctx.tr("tab_wall_btn"), cardW), colors.yellow, colors.black, "tab_wall_wiz", nil)
        end
        y = y + 2
    end

    local cfm = ctx.now() <= st.cfmLogoutUntil
    ui.btn(2, y, ui.center(ctx.tr(cfm and "set_cfm_logout" or "set_logout_cld"), cardW),
        cfm and colors.yellow or colors.red, cfm and colors.black or colors.white, "node_logout", nil)

    b.setCursorPos(1, h - 1) b.setTextColor(st.status.ok and colors.lime or colors.red) b.write(ui.clip(st.status.msg or "", w))

    ui.footerBar(colors.gray)
    ui.btn(1, h, " " .. ctx.tr("back") .. " ", colors.red, colors.white, "set_sub_back", nil)
    local hl = " " .. ctx.tr("home") .. " "
    ui.btn(w - ui.ulen(hl) + 1, h, hl, colors.blue, colors.white, "sys_go_home", nil)
end

local function renderBackupMenu(ctx)
    local ui = ctx.ui
    local b, w, h = ui.buf, ui.w, ui.h
    local cardW = w - 2
    ui.header(ctx, ctx.tr("bk_title"), colors.cyan, colors.black, true)

    -- Rows 2..5: 4 款可云端备份应用的本地/云端状态条
    for idx, sp in ipairs(BACKUP_SPECS) do
        local y = 1 + idx
        local rowBg = (idx % 2 == 1) and colors.gray or colors.black
        local hasLoc = fs.exists(sp.file)
        local hasCld = (st.cloudBackups[sp.id] ~= nil)

        b.setCursorPos(2, y) b.setBackgroundColor(sp.col) b.write(" ")
        b.setBackgroundColor(rowBg) b.write(string.rep(" ", cardW - 1))

        local cldTxt = ctx.tr(hasCld and "bk_cld_ok" or "bk_cld_no")
        local locTxt = ctx.tr(hasLoc and "bk_loc_ok" or "bk_loc_no")
        local cw, lw = ui.ulen(cldTxt), ui.ulen(locTxt)

        b.setCursorPos(4, y) b.setTextColor(colors.white)
        b.write(ui.clip(ctx.tr(sp.lbl), math.max(3, cardW - 4 - cw - lw - 2)))

        b.setCursorPos(w - cw - lw - 1, y)
        b.setTextColor(hasLoc and colors.lime or colors.lightGray) b.write(locTxt)
        b.setCursorPos(w - cw, y)
        b.setTextColor(hasCld and colors.cyan or colors.lightGray) b.write(cldTxt)
        b.setBackgroundColor(colors.black)
    end

    -- Row 7: 明确提示位置标记不跨服、不参与云端备份
    b.setCursorPos(2, 7) b.setTextColor(colors.orange)
    b.write(ui.clip(ctx.tr("bk_wp_note"), cardW))

    -- Row 9: 一键备份至云端
    ui.btn(2, 9, ui.center(ctx.tr("bk_btn_up"), cardW), colors.lime, colors.black, "bk_upload", nil)

    -- Row 11: 从云端恢复（二次点击防误覆盖）
    local cfmR = ctx.now() <= st.cfmRestoreUntil
    ui.btn(2, 11, ui.center(ctx.tr(cfmR and "bk_cfm_dn" or "bk_btn_dn"), cardW),
        cfmR and colors.yellow or colors.lightBlue, colors.black, "bk_restore", nil)

    -- Row 13: 刷新云端状态
    ui.btn(2, 13, ui.center(ctx.tr("bk_btn_chk"), cardW), colors.blue, colors.white, "bk_refresh", nil)

    local fb = {}
    ui.pushWrapped(fb, "", st.status.msg or "", st.status.ok and colors.lime or colors.red, cardW)
    for i = 1, math.min(3, #fb) do
        b.setCursorPos(2, 14 + i) b.setTextColor(fb[i].color) b.write(ui.clip(fb[i].text, cardW))
    end

    ui.footerBar(colors.gray)
    ui.btn(1, h, " " .. ctx.tr("back") .. " ", colors.red, colors.white, "bk_back", nil)
    local hl = " " .. ctx.tr("home") .. " "
    ui.btn(w - ui.ulen(hl) + 1, h, hl, colors.blue, colors.white, "sys_go_home", nil)
end

local function renderUpdateMenu(ctx)
    local ui = ctx.ui
    local upd = ctx.updater
    local b, w, h = ui.buf, ui.w, ui.h
    local cardW = w - 2
    ui.header(ctx, ctx.tr("upd_title"), colors.cyan, colors.black, true)

    local hasOs = (upd and upd.osUpdate ~= nil)
    local barCol = hasOs and colors.yellow or colors.lime
    for r = 2, 4 do
        b.setCursorPos(2, r) b.setBackgroundColor(barCol) b.write(" ")
        b.setBackgroundColor(colors.gray) b.write(string.rep(" ", cardW - 1))
    end
    b.setBackgroundColor(colors.gray)
    b.setCursorPos(4, 2) b.setTextColor(colors.white)
    b.write(ui.clip(ctx.tr("upd_cur_os") .. tostring(upd and upd.OS_VERSION or "11.3.0"), cardW - 3))

    b.setCursorPos(4, 3) b.setTextColor(hasOs and colors.yellow or colors.lime)
    local latestTxt = hasOs and ctx.tr("upd_os_avail", upd.osUpdate.version) or ctx.tr("upd_os_latest")
    b.write(ui.clip(ctx.tr("upd_cld_os") .. latestTxt, cardW - 3))

    local appCnt = (upd and upd.appUpdateCount) or 0
    b.setCursorPos(4, 4) b.setTextColor(appCnt > 0 and colors.yellow or colors.lightGray)
    b.write(ui.clip(ctx.tr("upd_app_cnt", appCnt), cardW - 3))
    b.setBackgroundColor(colors.black)

    local autoLbl = ctx.tr("upd_auto_lbl") .. fmtInterval(ctx, ctx.cfg.autoUpdateMin)
    ui.btn(2, 6, ui.center(autoLbl, cardW), colors.lightBlue, colors.black, "upd_cycle_auto", nil)
    ui.btn(2, 8, ui.center(ctx.tr("upd_check_now"), cardW), colors.blue, colors.white, "upd_check_now", nil)

    if hasOs then
        ui.btn(2, 10, ui.center(ctx.tr("upd_ota_now", upd.osUpdate.version), cardW), colors.lime, colors.black, "upd_ota_run", nil)
    else
        ui.btn(2, 10, ui.center(ctx.tr("upd_ota_reinstall"), cardW), colors.gray, colors.white, "upd_ota_run", nil)
    end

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

    local bw10 = math.floor((w - 3) / 2)
    local curThm = ctx.cfg.theme or "midnight"
    ui.btn(2,         10, ui.center(ctx.tr("set_lang_s", ctx.tr("lang_cur")), bw10), colors.yellow, colors.black, "set_open_lang",   nil)
    ui.btn(3 + bw10,  10, ui.center(ctx.tr("set_thm_s",  ctx.tr("thm_" .. curThm)), w - 2 - bw10 - 1), colors.purple, colors.white, "set_cycle_theme", nil)
    ui.btn(2, 12, ui.center(ctx.tr("set_node_btn"), w - 2),                     colors.lightBlue, colors.black, "set_open_node", nil)

    local hasOsUpd = (ctx.updater and ctx.updater.osUpdate ~= nil)
    ui.btn(2, 14, ui.center(ctx.tr(hasOsUpd and "set_upd_new_btn" or "set_upd_btn"), w - 2),
        hasOsUpd and colors.lime or colors.blue, hasOsUpd and colors.black or colors.white, "set_open_upd", nil)

    local curSfx = ctx.cfg.sfxMode or "normal"
    local sfxCol = (curSfx == "off") and colors.gray or ((curSfx == "soft") and colors.cyan or colors.lime)
    local sfxFg  = (curSfx == "off") and colors.lightGray or colors.black
    local bw = math.floor((w - 3) / 2)
    ui.btn(2,      16, ui.center(ctx.tr("set_chg_pin"), bw), colors.orange, colors.black, "set_chg_pin", nil)
    ui.btn(3 + bw, 16, ui.center(ctx.tr("set_sfx_s", ctx.tr("sfx_" .. curSfx)), w - 2 - bw - 1), sfxCol, sfxFg, "set_cycle_sfx", nil)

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
    version = "11.3.0",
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
    onOpen = function(ctx, launchData)
        local ov = (type(launchData) == "table" and launchData.openView) or nil
        st.view = (ov == "update" or ov == "node") and ov or "main"
        st.cfmLogoutUntil = 0
        st.cfmRestoreUntil = 0
        st.otaBusy = false
        st.status = { ok = true, msg = "" }
        if st.view == "update" and ctx and ctx.updater and ctx.updater.lastCheckAt == 0 then
            ctx.updater.checkNowSync(ctx)
        end
    end,
    render = function(ctx)
        if st.view == "lang" then renderLangMenu(ctx)
        elseif st.view == "node" then renderNodeMenu(ctx)
        elseif st.view == "backup" then renderBackupMenu(ctx)
        elseif st.view == "update" then renderUpdateMenu(ctx)
        else renderMain(ctx) end
    end,
    onClick = function(ctx, hb)
        if st.otaBusy then return false end
        local k, v = hb.kind, hb.val
        if k == "set_open_lang" then st.view = "lang" return true
        elseif k == "set_cycle_theme" then
            local nxt = ctx.ui.nextTheme(ctx.cfg.theme or "midnight")
            ctx.cfg.theme = nxt
            ctx.ui.applyTheme(nxt)
            ctx.saveCfg()
            if ctx.playSfx then ctx.playSfx("theme") end
            st.status = { ok = true, msg = ctx.tr("thm_switched", ctx.tr("thm_" .. nxt)) }
            return true
        elseif k == "set_cycle_sfx" then
            local nxt = ctx.sfx and ctx.sfx.nextMode(ctx.cfg.sfxMode or "normal") or "normal"
            ctx.cfg.sfxMode = nxt
            if ctx.sfx then ctx.sfx.setMode(nxt) end
            ctx.saveCfg()
            if nxt ~= "off" and ctx.playSfx then ctx.playSfx("ok") end
            st.status = { ok = true, msg = ctx.tr("sfx_switched", ctx.tr("sfx_" .. nxt)) }
            return true
        elseif k == "set_open_node" then st.view = "node" st.cfmLogoutUntil = 0 st.status = { ok = true, msg = "" } return true
        elseif k == "set_open_bk" then
            st.view = "backup"
            st.cfmRestoreUntil = 0
            st.status = { ok = true, msg = "" }
            if not st.bkLoaded then checkBackupStatus(ctx) end
            return true
        elseif k == "bk_back" then st.view = "node" st.cfmRestoreUntil = 0 st.status = { ok = true, msg = "" } return true
        elseif k == "bk_refresh" then checkBackupStatus(ctx) return true
        elseif k == "bk_upload" then runCloudBackup(ctx) return true
        elseif k == "bk_restore" then
            if ctx.now() > st.cfmRestoreUntil then
                st.cfmRestoreUntil = ctx.now() + 3.0
                st.status = { ok = false, msg = ctx.tr("bk_cfm_dn") }
            else
                st.cfmRestoreUntil = 0
                runCloudRestore(ctx)
            end
            return true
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
            if ctx.playSfx then ctx.playSfx(ctx.cfg.locks[v] and "toggle_off" or "toggle_on") end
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
        elseif k == "tab_toggle_disp" then if ctx.toggleDisplay then ctx.toggleDisplay() end return true
        elseif k == "tab_cycle_scale" then if ctx.cycleScale then ctx.cycleScale() end return true
        elseif k == "tab_wall_wiz" then if ctx.startWallWizard then ctx.startWallWizard() end return true
        elseif k == "tab_wall_clr" then if ctx.clearWallConfig then ctx.clearWallConfig() st.status = { ok = true, msg = ctx.tr("wall_cleared") } end return true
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
