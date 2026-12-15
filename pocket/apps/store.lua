-- ==========================================
-- Stealth OS App: 官方应用商店 v10.8 (/apps/store.lua)
-- 仅访问 Stealth OS 官方源 (api.stealthos.tech / get.stealthos.tech)
-- 功能：
--   1. [已装] 查看所有内置/插件应用详情与介绍、打开应用、热重载或卸载插件
--   2. [云端] 拉取官方商店清单，点选查看详情与介绍并一键安装/更新
--   3. [连接] 一键检测 MC HTTP、官方 API、官方商店、装机镜像连通性与延迟
-- ==========================================

local OFFICIAL_API    = "https://api.stealthos.tech"
local OFFICIAL_GET    = "https://get.stealthos.tech"
local OFFICIAL_STORE  = OFFICIAL_API .. "/store/index.json"
local OFFICIAL_HEALTH = OFFICIAL_API .. "/health"
local OFFICIAL_MIRROR = OFFICIAL_GET .. "/install.lua"

local st = {
    tab = "local",        -- "local" | "cloud" | "check"
    locPage = 1,
    cldPage = 1,
    selLocalId = nil,     -- 本地详情页选中的应用 ID
    selCloudItem = nil,   -- 云端详情页选中的条目
    detailScroll = 0,
    confirmUn = nil,
    confirmUntil = 0,
    cloudApps = {},
    diag = {
        tested = false,
        http = nil,       -- { ok, text }
        api = nil,
        store = nil,
        mirror = nil
    },
    status = { ok = true, msg = "" }
}

local function isOfficialUrl(url)
    if type(url) ~= "string" then return false end
    local low = string.lower(url)
    return low:find("^https://get%.stealthos%.tech/") ~= nil
        or low:find("^https://api%.stealthos%.tech/") ~= nil
end

local function appTagInfo(ctx, obj)
    if type(obj) == "table" and obj.system then
        return ctx.tr("st_sys"), colors.cyan
    elseif type(obj) == "table" and obj.category == "game" then
        return ctx.tr("st_game"), colors.magenta
    else
        return ctx.tr("st_3rd"), colors.lime
    end
end

local function resolveCloudName(ctx, item)
    if type(item) ~= "table" then return "?" end
    local i18n = item.name_i18n
    if type(i18n) == "table" then
        local nm = i18n[ctx.cfg.lang] or i18n.en or i18n.zh_cn
        if type(nm) == "string" and nm ~= "" then return nm end
    end
    return tostring(item.name or item.id or "?")
end

local function resolveAppDesc(ctx, app, cloudItem)
    if app and app.description then
        if type(app.description) == "function" then
            local ok, txt = pcall(app.description, ctx)
            if ok and type(txt) == "string" and txt ~= "" then return txt end
        elseif type(app.description) == "string" and app.description ~= "" then
            return app.description
        end
    end
    if type(cloudItem) == "table" then
        local di = cloudItem.desc_i18n
        if type(di) == "table" then
            local dt = di[ctx.cfg.lang] or di.en or di.zh_cn
            if type(dt) == "string" and dt ~= "" then return dt end
        end
        if type(cloudItem.description) == "string" and cloudItem.description ~= "" then
            return cloudItem.description
        end
    end
    return ctx.tr("st_no_desc")
end

local function fetchStore(ctx)
    if not ctx.net.httpEnabled() then
        st.status = { ok = false, msg = ctx.tr("st_no_http") }
        return
    end
    st.status = { ok = true, msg = ctx.tr("st_fetching") }
    ctx.redraw()

    local ok, _, data = ctx.net.httpGetJson(OFFICIAL_STORE)
    if not ok then
        st.status = { ok = false, msg = ctx.tr("st_fetch_err", tostring(data)) }
        return
    end
    if type(data.apps) ~= "table" then
        st.status = { ok = false, msg = ctx.tr("st_bad_json") }
        return
    end
    st.cloudApps = data.apps
    if ctx.updater then ctx.updater.cloudApps = data.apps ctx.updater.recomputeAppUpdates(ctx) end
    st.cldPage = 1
    st.status = { ok = true, msg = string.format("OK (%d)", #st.cloudApps) }
end

local function installCloudItem(ctx, item)
    if not item or type(item.id) ~= "string" then return end
    local url = tostring(item.url or "")
    if not url:find("^https?://") then
        url = OFFICIAL_GET .. "/" .. url:gsub("^/+", "")
    end
    if not isOfficialUrl(url) then
        st.status = { ok = false, msg = ctx.tr("st_bad_host") }
        return
    end
    st.status = { ok = true, msg = ctx.tr("st_dl_ing", item.id) }
    ctx.redraw()
    local ok, _, body = ctx.net.httpGet(url)
    if not ok then
        st.status = { ok = false, msg = ctx.tr("st_dl_err", tostring(body)) }
        return
    end
    local iok, ierr = ctx.apps.installCode(item.id, body)
    if iok then
        if ctx.updater then ctx.updater.recomputeAppUpdates(ctx) end
        st.status = { ok = true, msg = ctx.tr("st_dl_ok", item.id) }
    else
        st.status = { ok = false, msg = ctx.tr("st_dl_err", tostring(ierr)) }
    end
end

local function runDiagnostics(ctx)
    st.diag.tested = true
    st.diag.http = nil
    st.diag.api = nil
    st.diag.store = nil
    st.diag.mirror = nil
    st.status = { ok = true, msg = ctx.tr("st_chk_running") }
    ctx.redraw()

    if not ctx.net.httpEnabled() then
        st.diag.http   = { ok = false, text = ctx.tr("off") }
        st.diag.api    = { ok = false, text = "--" }
        st.diag.store  = { ok = false, text = "--" }
        st.diag.mirror = { ok = false, text = "--" }
        st.status = { ok = false, msg = ctx.tr("st_no_http") }
        return
    end

    st.diag.http = { ok = true, text = ctx.tr("on") }
    ctx.redraw()

    local allOk = true

    local ok1, code1, _, ms1 = ctx.net.httpGetJson(OFFICIAL_HEALTH)
    if ok1 then
        st.diag.api = { ok = true, text = string.format("OK %dms", ms1 or 0) }
    else
        allOk = false
        st.diag.api = { ok = false, text = (code1 and code1 > 0) and ("HTTP " .. code1) or "FAIL" }
    end
    ctx.redraw()

    local ok2, code2, data2, ms2 = ctx.net.httpGetJson(OFFICIAL_STORE)
    if ok2 and type(data2.apps) == "table" then
        st.cloudApps = data2.apps
        st.diag.store = { ok = true, text = string.format("OK(%d) %dms", #data2.apps, ms2 or 0) }
    else
        allOk = false
        st.diag.store = { ok = false, text = (code2 and code2 > 0) and ("HTTP " .. code2) or "FAIL" }
    end
    ctx.redraw()

    local ok3, code3, _, ms3 = ctx.net.httpGet(OFFICIAL_MIRROR)
    if ok3 then
        st.diag.mirror = { ok = true, text = string.format("OK %dms", ms3 or 0) }
    else
        allOk = false
        st.diag.mirror = { ok = false, text = (code3 and code3 > 0) and ("HTTP " .. code3) or "FAIL" }
    end

    st.status = { ok = allOk, msg = ctx.tr(allOk and "st_chk_done" or "st_chk_some_fail") }
end

local function renderTabs(ctx)
    local ui = ctx.ui
    local w = ui.w
    local tw3 = math.floor((w - 4) / 3)
    for i, tb in ipairs({
        { "local", ctx.tr("st_tab_loc"), colors.cyan,   colors.black },
        { "cloud", ctx.tr("st_tab_cld"), colors.lime,   colors.black },
        { "check", ctx.tr("st_tab_chk"), colors.orange, colors.black }
    }) do
        local on = (st.tab == tb[1])
        ui.btn(2 + (i - 1) * (tw3 + 1), 2, ui.center(tb[2], tw3), on and tb[3] or colors.gray, on and tb[4] or colors.white, "st_tab", tb[1])
    end
end

local function renderDescLines(ctx, descStr, topY, botY)
    local ui = ctx.ui
    local b, w = ui.buf, ui.w
    local ls = {}
    ui.pushWrapped(ls, "", descStr, colors.white, w - 2)
    local maxRows = math.max(1, botY - topY + 1)
    local maxScroll = math.max(0, #ls - maxRows)
    if st.detailScroll > maxScroll then st.detailScroll = maxScroll end
    if st.detailScroll < 0 then st.detailScroll = 0 end

    for r = 0, maxRows - 1 do
        local row = ls[st.detailScroll + r + 1]
        if not row then break end
        b.setCursorPos(2, topY + r)
        b.setTextColor(row.color)
        b.write(ui.clip(row.text, w - 2))
    end
    return maxScroll
end

local function renderLocalDetail(ctx, app)
    local ui = ctx.ui
    local b, w, h = ui.buf, ui.w, ui.h
    local okT, tStr = pcall(app.title, ctx)
    local titleStr = (okT and tStr) or app.id
    local tag = appTagInfo(ctx, app)
    local author = tostring(app.author or "StealthOS")

    local accent = (app.icon and app.icon.bg) or (app.system and colors.cyan or colors.lime)
    for r = 2, 4 do
        b.setCursorPos(2, r) b.setBackgroundColor(accent) b.write(" ")
        b.setBackgroundColor(colors.gray) b.write(string.rep(" ", w - 3))
    end
    b.setBackgroundColor(colors.gray)
    b.setCursorPos(4, 2) b.setTextColor(colors.yellow) b.write(ui.clip(titleStr, w - 5))
    b.setCursorPos(4, 3) b.setTextColor(colors.white)  b.write(ui.clip("v" .. tostring(app.version or "1.0") .. " | " .. app.id, w - 5))
    b.setCursorPos(4, 4) b.setTextColor(colors.lightGray) b.write(ui.clip(tag .. " | " .. author, w - 5))
    b.setBackgroundColor(colors.black)
    b.setCursorPos(2, 6) b.setTextColor(colors.lightBlue) b.write(ctx.tr("st_desc_lbl"))

    local desc = resolveAppDesc(ctx, app, nil)
    local maxScroll = renderDescLines(ctx, desc, 7, h - 5)

    -- 操作按钮行 (h - 3)
    local actY = h - 3
    local canOpen = (app.id ~= "store") and ctx.apps.canAccess(ctx, app)
    if not app.system then
        local cf = (st.confirmUn == app.id)
        local bw = math.floor((w - 3) / 2)
        if canOpen then
            ui.btn(2, actY, ui.center(ctx.tr("st_open_app"), bw), colors.lime, colors.black, "st_open_target", app.id)
            ui.btn(3 + bw, actY, ui.center(ctx.tr(cf and "st_cfm_un" or "st_uninst"), bw),
                cf and colors.yellow or colors.red, cf and colors.black or colors.white, "st_uninst", app.id)
        else
            ui.btn(2, actY, ui.center(ctx.tr(cf and "st_cfm_un" or "st_uninst"), w - 2),
                cf and colors.yellow or colors.red, cf and colors.black or colors.white, "st_uninst", app.id)
        end
    elseif canOpen then
        ui.btn(2, actY, ui.center(ctx.tr("st_open_app"), w - 2), colors.lime, colors.black, "st_open_target", app.id)
    else
        b.setCursorPos(2, actY) b.setTextColor(colors.gray) b.write(ui.clip(ctx.tr("st_sys_prot"), w - 2))
    end

    -- 翻页滚动按钮（如果介绍超过可视区）
    if maxScroll > 0 then
        local ul, dl = " " .. ctx.tr("up") .. " ", " " .. ctx.tr("dn") .. " "
        ui.btn(w - ui.ulen(dl) + 1, 6, dl, st.detailScroll < maxScroll and colors.lightBlue or colors.gray, colors.black, "st_det_dn", nil)
        ui.btn(w - ui.ulen(dl) - ui.ulen(ul), 6, ul, st.detailScroll > 0 and colors.lightBlue or colors.gray, colors.black, "st_det_up", nil)
    end
end

local function renderCloudDetail(ctx, item)
    local ui = ctx.ui
    local b, w, h = ui.buf, ui.w, ui.h
    local installed = ctx.apps.get(item.id)
    local author = tostring(item.author or "StealthOS")

    local accent = installed and colors.lime or colors.lightBlue
    for r = 2, 4 do
        b.setCursorPos(2, r) b.setBackgroundColor(accent) b.write(" ")
        b.setBackgroundColor(colors.gray) b.write(string.rep(" ", w - 3))
    end
    b.setBackgroundColor(colors.gray)
    b.setCursorPos(4, 2) b.setTextColor(colors.yellow) b.write(ui.clip(resolveCloudName(ctx, item), w - 5))
    local verLine = ctx.tr("st_cld_ver") .. tostring(item.version or "1.0")
    if installed then verLine = verLine .. " / " .. tostring(installed.version or "?") end
    b.setCursorPos(4, 3) b.setTextColor(colors.white)     b.write(ui.clip(verLine, w - 5))
    local cTag, cTagCol = appTagInfo(ctx, item)
    local metaLine = "[" .. cTag .. "] " .. tostring(item.id) .. " | " .. author
    local metaCol = (item.category == "game") and cTagCol or colors.lightGray
    if item.localOnly then metaLine = ctx.tr("st_need_local") .. " " .. tostring(item.id) metaCol = colors.orange end
    b.setCursorPos(4, 4) b.setTextColor(metaCol) b.write(ui.clip(metaLine, w - 5))
    b.setBackgroundColor(colors.black)
    b.setCursorPos(2, 6) b.setTextColor(colors.lightBlue) b.write(ctx.tr("st_desc_lbl"))

    local desc = resolveAppDesc(ctx, installed, item)
    local maxScroll = renderDescLines(ctx, desc, 7, h - 5)

    local actY = h - 3
    if not installed then
        ui.btn(2, actY, ui.center(ctx.tr("st_install"), w - 2), colors.lime, colors.black, "st_dl_app", item)
    elseif tostring(installed.version) ~= tostring(item.version) then
        local bw = math.floor((w - 3) / 2)
        ui.btn(2,      actY, ui.center(ctx.tr("st_update"),   bw), colors.yellow, colors.black, "st_dl_app",      item)
        ui.btn(3 + bw, actY, ui.center(ctx.tr("st_open_app"), bw), colors.lime,   colors.black, "st_open_target", item.id)
    else
        local bw = math.floor((w - 3) / 2)
        ui.btn(2,      actY, ui.center(ctx.tr("st_open_app"),     bw), colors.lime, colors.black, "st_open_target", item.id)
        ui.btn(3 + bw, actY, ui.center(ctx.tr("st_installed_up"), bw), colors.gray, colors.white, "st_dl_app",      item)
    end

    if maxScroll > 0 then
        local ul, dl = " " .. ctx.tr("up") .. " ", " " .. ctx.tr("dn") .. " "
        ui.btn(w - ui.ulen(dl) + 1, 6, dl, st.detailScroll < maxScroll and colors.lightBlue or colors.gray, colors.black, "st_det_dn", nil)
        ui.btn(w - ui.ulen(dl) - ui.ulen(ul), 6, ul, st.detailScroll > 0 and colors.lightBlue or colors.gray, colors.black, "st_det_up", nil)
    end
end

local function renderLocalList(ctx)
    local ui = ctx.ui
    local b, w, h = ui.buf, ui.w, ui.h
    local list = ctx.apps.list
    local top, per = 4, math.max(1, (h - 4) - 4 + 1)
    local tot = math.max(1, math.ceil(#list / per))
    if st.locPage > tot then st.locPage = tot end
    if st.locPage < 1 then st.locPage = 1 end

    local s, e = (st.locPage - 1) * per + 1, math.min(#list, st.locPage * per)
    for i = s, e do
        local app, y = list[i], top + (i - s)
        local okT, tStr = pcall(app.title, ctx)
        local tag, tagCol = appTagInfo(ctx, app)
        local ver = "v" .. tostring(app.version or "1.0")
        b.setCursorPos(1, y)
        b.setTextColor(tagCol)
        b.write("[" .. tag .. "]")
        local used = ui.ulen("[" .. tag .. "]") + 1
        b.setTextColor(colors.white)
        b.write(" " .. ui.clip((okT and tStr) or app.id, math.max(4, w - used - #ver - 1)))
        b.setCursorPos(w - #ver + 1, y) b.setTextColor(colors.gray) b.write(ver)
        ui.addHit(1, w, y, y, "st_loc_pick", app.id)
    end

    if tot > 1 then
        local pl, nl = " " .. ctx.tr("prev") .. " ", " " .. ctx.tr("next") .. " "
        ui.btn(1, h - 3, pl, st.locPage > 1 and colors.lightBlue or colors.gray, colors.black, "st_loc_prev", nil)
        local pg = string.format("%d/%d", st.locPage, tot)
        b.setCursorPos(math.floor((w - #pg) / 2) + 1, h - 3) b.setTextColor(colors.white) b.write(pg)
        ui.btn(w - ui.ulen(nl) + 1, h - 3, nl, st.locPage < tot and colors.lightBlue or colors.gray, colors.black, "st_loc_next", nil)
    else
        ui.btn(2, h - 3, ui.center(ctx.tr("st_rescan"), w - 2), colors.blue, colors.white, "st_rescan", nil)
    end
end

local function renderCloudList(ctx)
    local ui = ctx.ui
    local b, w, h = ui.buf, ui.w, ui.h
    if not ctx.net.httpEnabled() then
        b.setCursorPos(2, 5) b.setTextColor(colors.red) b.write(ui.clip(ctx.tr("st_no_http"), w - 2))
        return
    end

    local list = st.cloudApps
    if #list == 0 then
        b.setCursorPos(2, 5) b.setTextColor(colors.gray) b.write(ui.clip(ctx.tr("st_empty_cld"), w - 2))
        ui.btn(2, 8, ui.center(ctx.tr("st_refresh"), w - 2), colors.lime, colors.black, "st_fetch", nil)
        return
    end

    local top, per = 4, math.max(1, (h - 4) - 4 + 1)
    local tot = math.max(1, math.ceil(#list / per))
    if st.cldPage > tot then st.cldPage = tot end
    if st.cldPage < 1 then st.cldPage = 1 end

    local s, e = (st.cldPage - 1) * per + 1, math.min(#list, st.cldPage * per)
    for i = s, e do
        local item, y = list[i], top + (i - s)
        local installed = ctx.apps.get(item.id)
        local actLbl, actBg, actFg
        if not installed then
            actLbl, actBg, actFg = " " .. ctx.tr("st_install") .. " ", colors.lime, colors.black
        elseif tostring(installed.version) ~= tostring(item.version) then
            actLbl, actBg, actFg = " " .. ctx.tr("st_update") .. " ", colors.yellow, colors.black
        else
            actLbl, actBg, actFg = " " .. ctx.tr("st_got") .. " ", colors.gray, colors.white
        end
        local aw = ui.ulen(actLbl)
        local rowBg = ((i - s) % 2 == 0) and colors.gray or colors.black
        local cTag, cTagCol = appTagInfo(ctx, item)
        local pfx = "[" .. cTag .. "]"
        local pfxW = ui.ulen(pfx)
        b.setCursorPos(2, y) b.setBackgroundColor(rowBg) b.write(string.rep(" ", w - 2))
        b.setCursorPos(2, y) b.setTextColor(cTagCol) b.write(pfx)
        b.setTextColor(colors.white)
        b.write(" " .. ui.clip(resolveCloudName(ctx, item), math.max(3, w - aw - pfxW - 3)))
        b.setBackgroundColor(colors.black)
        ui.addHit(2, w - aw - 1, y, y, "st_cld_pick", item)
        ui.btn(w - aw, y, actLbl, actBg, actFg, "st_cld_pick", item)
    end

    if tot > 1 then
        ui.btn(1, h - 3, " < ", st.cldPage > 1 and colors.lightBlue or colors.gray, colors.black, "st_cld_prev", nil)
        ui.btn(5, h - 3, ui.center(ctx.tr("st_refresh"), w - 9), colors.blue, colors.white, "st_fetch", nil)
        ui.btn(w - 2, h - 3, " > ", st.cldPage < tot and colors.lightBlue or colors.gray, colors.black, "st_cld_next", nil)
    else
        ui.btn(2, h - 3, ui.center(ctx.tr("st_refresh"), w - 2), colors.blue, colors.white, "st_fetch", nil)
    end
end

local function renderCheck(ctx)
    local ui = ctx.ui
    local b, w, h = ui.buf, ui.w, ui.h

    b.setCursorPos(2, 4) b.setTextColor(colors.cyan) b.write(ui.clip(ctx.tr("st_official_only"), w - 2))

    local rows = {
        { lbl = ctx.tr("st_chk_http"),   res = st.diag.http },
        { lbl = ctx.tr("st_chk_api"),    res = st.diag.api },
        { lbl = ctx.tr("st_chk_store"),  res = st.diag.store },
        { lbl = ctx.tr("st_chk_mirror"), res = st.diag.mirror }
    }
    for i, r in ipairs(rows) do
        local y = 5 + i * 2 - 1
        local dotCol = (not r.res) and colors.lightGray or (r.res.ok and colors.lime or colors.red)
        b.setCursorPos(2, y) b.setBackgroundColor(dotCol) b.write(" ")
        b.setBackgroundColor(colors.gray) b.write(string.rep(" ", w - 3))
        b.setCursorPos(4, y) b.setTextColor(colors.white) b.write(ui.clip(r.lbl, 10))
        local txt = r.res and r.res.text or (st.diag.tested and "..." or "--")
        local col = (not r.res) and colors.lightGray or (r.res.ok and colors.lime or colors.red)
        b.setCursorPos(w - ui.ulen(txt), y) b.setTextColor(col) b.write(txt)
        b.setBackgroundColor(colors.black)
    end

    ui.btn(2, h - 3, ui.center(ctx.tr("st_chk_run"), w - 2), colors.lime, colors.black, "st_run_diag", nil)
end

return {
    id = "store",
    version = "10.8.0",
    order = 60,
    system = true,
    author = "StealthOS",
    authKey = nil,
    icon = { glyph = "[+]", bg = colors.lightBlue, iconFg = colors.white, titleFg = colors.black, subFg = colors.white },
    title = function(ctx) return ctx.tr("app_store") end,
    subtitle = function(ctx) return ctx.tr("sub_store") end,
    description = function(ctx) return ctx.tr("desc_store") end,
    serverMode = function() return "desktop", nil end,
    onOpen = function()
        st.tab = "local"
        st.selLocalId = nil
        st.selCloudItem = nil
        st.detailScroll = 0
        st.confirmUn = nil
        st.status = { ok = true, msg = "" }
    end,
    render = function(ctx)
        local ui = ctx.ui
        local b, w, h = ui.buf, ui.w, ui.h
        if st.confirmUn and ctx.now() > st.confirmUntil then st.confirmUn = nil end

        local inDetail = (st.selLocalId ~= nil) or (st.selCloudItem ~= nil)
        ui.header(ctx, ctx.tr(inDetail and "st_detail_t" or "st_title"), colors.lightBlue, colors.black, true)

        if st.selLocalId then
            local app = ctx.apps.get(st.selLocalId)
            if not app then st.selLocalId = nil else renderLocalDetail(ctx, app) end
        elseif st.selCloudItem then
            renderCloudDetail(ctx, st.selCloudItem)
        else
            renderTabs(ctx)
            if st.tab == "local" then renderLocalList(ctx)
            elseif st.tab == "cloud" then renderCloudList(ctx)
            else renderCheck(ctx) end
        end

        b.setCursorPos(1, h - 1)
        b.setTextColor(st.status.ok and colors.lime or colors.red)
        b.write(ui.clip(st.status.msg ~= "" and st.status.msg or (st.tab == "check" and not st.diag.tested and ctx.tr("st_chk_wait") or ""), w))

        ui.footerBar(colors.gray)
        if inDetail then
            ui.btn(1, h, " " .. ctx.tr("back") .. " ", colors.red, colors.white, "st_det_back", nil)
            local hl = " " .. ctx.tr("home") .. " "
            ui.btn(w - ui.ulen(hl) + 1, h, hl, colors.blue, colors.white, "sys_go_home", nil)
        else
            ui.btn(1, h, " " .. ctx.tr("home") .. " ", colors.red, colors.white, "sys_go_home", nil)
        end
    end,
    onClick = function(ctx, hb)
        local k, v = hb.kind, hb.val
        if k == "st_tab" then
            st.tab, st.selLocalId, st.selCloudItem, st.detailScroll, st.confirmUn = v, nil, nil, 0, nil
            st.status = { ok = true, msg = "" }
            if v == "cloud" then
                if #st.cloudApps == 0 and ctx.updater and type(ctx.updater.cloudApps) == "table" then st.cloudApps = ctx.updater.cloudApps end
                if #st.cloudApps == 0 then fetchStore(ctx) end
            end
            if v == "check" and not st.diag.tested then runDiagnostics(ctx) end
            return true
        elseif k == "st_loc_pick" then st.selLocalId, st.selCloudItem, st.detailScroll, st.confirmUn = v, nil, 0, nil return true
        elseif k == "st_cld_pick" then st.selCloudItem, st.selLocalId, st.detailScroll, st.confirmUn = v, nil, 0, nil return true
        elseif k == "st_det_back" then st.selLocalId, st.selCloudItem, st.detailScroll, st.confirmUn = nil, nil, 0, nil return true
        elseif k == "st_det_up" then st.detailScroll = math.max(0, st.detailScroll - 2) return true
        elseif k == "st_det_dn" then st.detailScroll = st.detailScroll + 2 return true
        elseif k == "st_open_target" then ctx.openApp(v) return true
        elseif k == "st_loc_prev" then st.locPage = math.max(1, st.locPage - 1) return true
        elseif k == "st_loc_next" then st.locPage = st.locPage + 1 return true
        elseif k == "st_cld_prev" then st.cldPage = math.max(1, st.cldPage - 1) return true
        elseif k == "st_cld_next" then st.cldPage = st.cldPage + 1 return true
        elseif k == "st_rescan" then
            local cnt = ctx.apps.reloadAll("store")
            st.status = { ok = true, msg = ctx.tr("st_rescan_ok", cnt) }
            return true
        elseif k == "st_uninst" then
            if st.confirmUn ~= v then
                st.confirmUn, st.confirmUntil = v, ctx.now() + 3.0
                st.status = { ok = false, msg = ctx.tr("p_tap_cfm") }
            else
                st.confirmUn = nil
                local ok, err = ctx.apps.uninstall(v)
                if ok then
                    st.selLocalId = nil
                    st.status = { ok = true, msg = ctx.tr("st_uninst_ok", v) }
                else
                    st.status = { ok = false, msg = tostring(err) }
                end
            end
            return true
        elseif k == "st_fetch" then fetchStore(ctx) return true
        elseif k == "st_dl_app" then installCloudItem(ctx, v) return true
        elseif k == "st_run_diag" then runDiagnostics(ctx) return true end
        return false
    end,
    onScroll = function(_, dir)
        if st.selLocalId or st.selCloudItem then
            st.detailScroll = math.max(0, st.detailScroll + dir)
            return true
        elseif st.tab == "local" then st.locPage = math.max(1, st.locPage + dir) return true
        elseif st.tab == "cloud" then st.cldPage = math.max(1, st.cldPage + dir) return true end
        return false
    end
}
