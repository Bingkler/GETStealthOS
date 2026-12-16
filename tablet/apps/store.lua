-- ==========================================
-- Stealth OS App: 官方应用商店 v11.1 (/apps/store.lua)
-- 仅访问 Stealth OS 官方源 (api.stealthos.tech / get.stealthos.tech)
-- 功能：
--   1. [已装] 与 [云端] 均配备顶部实时搜索框，支持 English / 简体中文 / 繁體中文 全量三语搜索
--   2. 支持按名称、ID、简介及分类标签（游戏/遊戲/game、应用/應用/app、内置/內置/sys）即时过滤
--   3. [连接] 一键检测 MC HTTP、官方 API、官方商店、装机镜像连通性与延迟
-- ==========================================

local OFFICIAL_API    = "https://api.stealthos.tech"
local OFFICIAL_GET    = "https://get.stealthos.tech"
local OFFICIAL_STORE  = OFFICIAL_API .. "/store/index.json"
local OFFICIAL_HEALTH = OFFICIAL_API .. "/health"
local OFFICIAL_MIRROR = OFFICIAL_GET .. "/install.lua"
local SEARCH_LANGS    = { "en", "zh_cn", "zh_hk" }

local st = {
    tab = "local",        -- "local" | "cloud" | "check"
    locPage = 1,
    cldPage = 1,
    locQuery = "",        -- 已装页面三语搜索关键词
    cldQuery = "",        -- 云端页面三语搜索关键词
    searchCache = {},     -- [appId] = lowercased tri-lingual search haystack
    selLocalId = nil,
    selCloudItem = nil,
    detailScroll = 0,
    confirmUn = nil,
    confirmUntil = 0,
    cloudApps = {},
    diag = {
        tested = false,
        http = nil,
        api = nil,
        store = nil,
        mirror = nil
    },
    status = { ok = true, msg = "" }
}

local function formatCompatSummary(ctx, comp, fallbackMin)
    if type(comp) == "table" then
        local parts = {}
        if type(comp.pocket) == "string" and comp.pocket ~= "" then
            table.insert(parts, ctx.tr("dev_pocket") .. "v" .. comp.pocket .. "+")
        end
        if type(comp.tablet) == "string" and comp.tablet ~= "" then
            table.insert(parts, ctx.tr("dev_tablet") .. "v" .. comp.tablet .. "+")
        end
        if #parts > 0 then return table.concat(parts, "/") end
    end
    if type(fallbackMin) == "string" and fallbackMin ~= "" then
        return "OS v" .. fallbackMin .. "+"
    end
    return nil
end

local function checkCompat(ctx, item)
    if ctx.updater and type(ctx.updater.checkAppCompat) == "function" then
        return ctx.updater.checkAppCompat(item)
    end
    return true, "ok", nil, nil
end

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

-- ================= [全量三语搜索索引与匹配器] =================

local function findCloudById(ctx, id)
    for _, it in ipairs(st.cloudApps) do
        if it.id == id then return it end
    end
    if ctx.updater and type(ctx.updater.cloudApps) == "table" then
        for _, it in ipairs(ctx.updater.cloudApps) do
            if it.id == id then return it end
        end
    end
    return nil
end

local function categoryKeywords(obj)
    if type(obj) ~= "table" then return "" end
    if obj.system then
        return "sys system builtin 内置 內置 系统 系統"
    elseif obj.category == "game" then
        return "game arcade 游戏 遊戲"
    else
        return "app plugin 应用 應用 插件"
    end
end

local function cloudHaystack(item)
    if type(item) ~= "table" then return "" end
    local parts = {
        tostring(item.id or ""),
        tostring(item.name or ""),
        tostring(item.description or ""),
        tostring(item.author or ""),
        categoryKeywords(item)
    }
    if type(item.name_i18n) == "table" then
        for _, v in pairs(item.name_i18n) do table.insert(parts, tostring(v)) end
    end
    if type(item.desc_i18n) == "table" then
        for _, v in pairs(item.desc_i18n) do table.insert(parts, tostring(v)) end
    end
    return string.lower(table.concat(parts, " "))
end

local function localHaystack(ctx, app)
    local cached = st.searchCache[app.id]
    if cached then return cached end

    local parts = {
        tostring(app.id or ""),
        tostring(app.author or ""),
        categoryKeywords(app)
    }
    -- 构造轻量只读代理 ctx，依次读取 en / zh_cn / zh_hk 三语标题、副标题与简介
    for _, lg in ipairs(SEARCH_LANGS) do
        local proxy = {
            cfg = { lang = lg },
            tr = function(k, ...) return ctx.lang.tr(lg, k, ...) end,
            desktopInfo = ctx.desktopInfo or {},
            auth = ctx.auth or {}
        }
        if type(app.title) == "function" then
            local ok, s = pcall(app.title, proxy)
            if ok and type(s) == "string" then table.insert(parts, s) end
        elseif type(app.title) == "string" then
            table.insert(parts, app.title)
        end
        if type(app.subtitle) == "function" then
            local ok, s = pcall(app.subtitle, proxy)
            if ok and type(s) == "string" then table.insert(parts, s) end
        elseif type(app.subtitle) == "string" then
            table.insert(parts, app.subtitle)
        end
        if type(app.description) == "function" then
            local ok, s = pcall(app.description, proxy)
            if ok and type(s) == "string" then table.insert(parts, s) end
        elseif type(app.description) == "string" then
            table.insert(parts, app.description)
        end
    end

    local cld = findCloudById(ctx, app.id)
    if cld then table.insert(parts, cloudHaystack(cld)) end

    local hay = string.lower(table.concat(parts, " "))
    st.searchCache[app.id] = hay
    return hay
end

local function matchQuery(haystack, rawQuery)
    local q = string.lower(tostring(rawQuery or "")):match("^%s*(.-)%s*$")
    if q == "" then return true end
    -- 支持多关键词空格分词 AND 匹配
    for tok in q:gmatch("%S+") do
        if not haystack:find(tok, 1, true) then return false end
    end
    return true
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
    st.searchCache = {}
    if ctx.updater then ctx.updater.cloudApps = data.apps ctx.updater.recomputeAppUpdates(ctx) end
    st.cldPage = 1
    st.status = { ok = true, msg = string.format("OK (%d)", #st.cloudApps) }
end

local function installCloudItem(ctx, item)
    if not item or type(item.id) ~= "string" then return end
    local okComp, reason, reqOs = checkCompat(ctx, item)
    if not okComp then
        if ctx.playSfx then ctx.playSfx("error") end
        if reason == "device" then
            st.status = { ok = false, msg = ctx.tr("st_dev_na_err") }
        else
            st.status = { ok = false, msg = ctx.tr("st_os_low_err", tostring(reqOs)) }
        end
        return
    end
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
        st.searchCache = {}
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
    local cardW = w - 2
    local w1 = math.floor((cardW - 2) / 3)
    local w3 = w1
    local w2 = cardW - w1 - w3 - 2
    local cols = {
        { id = "local", lbl = ctx.tr("st_tab_loc"), col = colors.cyan,   fg = colors.black, x = 2,               w = w1 },
        { id = "cloud", lbl = ctx.tr("st_tab_cld"), col = colors.lime,   fg = colors.black, x = 2 + w1 + 1,      w = w2 },
        { id = "check", lbl = ctx.tr("st_tab_chk"), col = colors.orange, fg = colors.black, x = 2 + w1 + w2 + 2, w = w3 }
    }
    for _, tb in ipairs(cols) do
        local on = (st.tab == tb.id)
        ui.btn(tb.x, 2, ui.center(tb.lbl, tb.w), on and tb.col or colors.gray, on and tb.fg or colors.lightGray, "st_tab", tb.id)
    end
end

-- Row 3: 紧凑三语实时搜索栏（直接打字即搜）
local function renderSearchBar(ctx, query, clrKind)
    local ui = ctx.ui
    local b, w = ui.buf, ui.w
    local cardW = w - 2
    local hasQ = (query ~= "")
    local clrW = hasQ and 3 or 0
    local boxW = cardW - (hasQ and (clrW + 1) or 0)

    b.setCursorPos(2, 3)
    b.setBackgroundColor(hasQ and colors.blue or colors.brown)
    b.setTextColor(hasQ and colors.yellow or colors.cyan)
    b.write(" ? ")

    local innerW = math.max(1, boxW - 3)
    if hasQ then
        local show = query .. "_"
        local chs = ui.uchars(show)
        if #chs > innerW then
            show = ".." .. table.concat(chs, "", #chs - (innerW - 3), #chs)
        end
        b.setTextColor(colors.white)
        b.write(show .. string.rep(" ", math.max(0, innerW - ui.ulen(show))))
        b.setBackgroundColor(colors.black)
        ui.btn(2 + boxW + 1, 3, " X ", colors.orange, colors.black, clrKind, nil)
    else
        local ph = ui.clip(ctx.tr("st_src_ph"), innerW)
        b.setTextColor(colors.lightGray)
        b.write(ph .. string.rep(" ", math.max(0, innerW - ui.ulen(ph))))
        b.setBackgroundColor(colors.black)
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
    local tag, tagCol = appTagInfo(ctx, app)
    local author = tostring(app.author or "StealthOS")

    local accent = (app.icon and app.icon.bg) or tagCol
    ui.card(2, 2, w - 2, 3, accent, colors.gray)
    b.setBackgroundColor(colors.gray)
    b.setCursorPos(4, 2) b.setTextColor(colors.yellow) b.write(ui.clip(titleStr, w - 5))
    b.setCursorPos(4, 3) b.setTextColor(colors.white)  b.write(ui.clip("v" .. tostring(app.version or "1.0") .. " | " .. app.id, w - 5))
    b.setCursorPos(4, 4) b.setTextColor(tagCol)        b.write("[" .. tag .. "] ")
    b.setTextColor(colors.lightGray)                   b.write(ui.clip(author, w - 8 - ui.ulen(tag)))
    b.setBackgroundColor(colors.black)
    b.setCursorPos(2, 6) b.setTextColor(colors.lightBlue) b.write(ctx.tr("st_desc_lbl"))

    local desc = resolveAppDesc(ctx, app, findCloudById(ctx, app.id))
    local maxScroll = renderDescLines(ctx, desc, 7, h - 5)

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
        b.setCursorPos(2, actY) b.setTextColor(colors.lightGray) b.write(ui.clip(ctx.tr("st_sys_prot"), w - 2))
    end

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
    local cTag, cTagCol = appTagInfo(ctx, item)

    local accent = installed and colors.lime or cTagCol
    ui.card(2, 2, w - 2, 3, accent, colors.gray)
    b.setBackgroundColor(colors.gray)
    b.setCursorPos(4, 2) b.setTextColor(colors.yellow) b.write(ui.clip(resolveCloudName(ctx, item), w - 5))
    local verLine = ctx.tr("st_cld_ver") .. tostring(item.version or "1.0")
    if installed then verLine = verLine .. " / " .. tostring(installed.version or "?") end
    b.setCursorPos(4, 3) b.setTextColor(colors.white) b.write(ui.clip(verLine, w - 5))
    local okComp, reason, reqOs, compTbl = checkCompat(ctx, item)
    local compSum = formatCompatSummary(ctx, compTbl, reqOs)
    local metaLine = compSum and ctx.tr("st_compat_lbl", compSum) or ("[" .. cTag .. "] " .. tostring(item.id))
    local metaCol = (item.category == "game") and cTagCol or colors.lightGray
    if not okComp then
        metaCol = colors.red
        if reason == "version" then metaLine = ctx.tr("st_min_os", tostring(reqOs)) .. "!" end
    elseif item.localOnly then
        metaLine = ctx.tr("st_need_local") .. " " .. (compSum or tostring(item.id))
        metaCol = colors.orange
    end
    b.setCursorPos(4, 4) b.setTextColor(metaCol) b.write(ui.clip(metaLine, w - 5))
    b.setBackgroundColor(colors.black)
    b.setCursorPos(2, 6) b.setTextColor(colors.lightBlue) b.write(ctx.tr("st_desc_lbl"))

    local desc = resolveAppDesc(ctx, installed, item)
    local maxScroll = renderDescLines(ctx, desc, 7, h - 5)

    local actY = h - 3
    if not okComp and reason == "device" then
        ui.btn(2, actY, ui.center(ctx.tr("st_dev_na_btn"), w - 2), colors.red, colors.white, "st_dev_blocked", nil)
    elseif not okComp then
        ui.btn(2, actY, ui.center(ctx.tr("st_os_low_btn", tostring(reqOs)), w - 2), colors.red, colors.white, "st_go_os_upd", reqOs)
    elseif not installed then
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
    renderSearchBar(ctx, st.locQuery, "st_loc_clr")

    local filtered = {}
    for _, app in ipairs(ctx.apps.list) do
        if matchQuery(localHaystack(ctx, app), st.locQuery) then
            table.insert(filtered, app)
        end
    end

    local top, per = 5, math.max(1, (h - 4) - 5 + 1)
    local tot = math.max(1, math.ceil(#filtered / per))
    if st.locPage > tot then st.locPage = tot end
    if st.locPage < 1 then st.locPage = 1 end

    if #filtered == 0 then
        ui.card(2, 6, w - 2, 3, colors.orange, colors.gray)
        b.setBackgroundColor(colors.gray)
        b.setCursorPos(4, 7) b.setTextColor(colors.white) b.write(ui.clip(ctx.tr("st_src_empty"), w - 5))
        b.setBackgroundColor(colors.black)
        if st.locQuery ~= "" then
            ui.btn(2, 10, ui.center(ctx.tr("st_src_clr"), w - 2), colors.orange, colors.black, "st_loc_clr", nil)
        end
    else
        local s, e = (st.locPage - 1) * per + 1, math.min(#filtered, st.locPage * per)
        for i = s, e do
            local app, y = filtered[i], top + (i - s)
            local okT, tStr = pcall(app.title, ctx)
            local tag, tagCol = appTagInfo(ctx, app)
            local ver = "v" .. tostring(app.version or "1.0")
            local rowBg = ((i - s) % 2 == 0) and colors.gray or colors.black

            b.setCursorPos(2, y) b.setBackgroundColor(tagCol) b.write(" ")
            b.setBackgroundColor(rowBg) b.write(string.rep(" ", w - 3))
            b.setCursorPos(3, y) b.setTextColor(tagCol) b.write("[" .. tag .. "]")
            local used = 3 + ui.ulen("[" .. tag .. "]")
            b.setTextColor(colors.white)
            b.write(" " .. ui.clip((okT and tStr) or app.id, math.max(3, w - used - #ver - 1)))
            b.setCursorPos(w - #ver, y) b.setTextColor(colors.lightGray) b.write(ver)
            b.setBackgroundColor(colors.black)
            ui.addHit(2, w - 1, y, y, "st_loc_pick", app.id)
        end
    end

    if tot > 1 then
        local pl, nl = " " .. ctx.tr("prev") .. " ", " " .. ctx.tr("next") .. " "
        ui.btn(2, h - 3, pl, st.locPage > 1 and colors.lightBlue or colors.gray, colors.black, "st_loc_prev", nil)
        local pg = string.format("%d/%d", st.locPage, tot)
        b.setCursorPos(math.floor((w - #pg) / 2) + 1, h - 3) b.setTextColor(colors.white) b.write(pg)
        ui.btn(w - ui.ulen(nl), h - 3, nl, st.locPage < tot and colors.lightBlue or colors.gray, colors.black, "st_loc_next", nil)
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

    renderSearchBar(ctx, st.cldQuery, "st_cld_clr")

    if #st.cloudApps == 0 then
        ui.card(2, 6, w - 2, 3, colors.cyan, colors.gray)
        b.setBackgroundColor(colors.gray)
        b.setCursorPos(4, 7) b.setTextColor(colors.lightGray) b.write(ui.clip(ctx.tr("st_empty_cld"), w - 5))
        b.setBackgroundColor(colors.black)
        ui.btn(2, 10, ui.center(ctx.tr("st_refresh"), w - 2), colors.lime, colors.black, "st_fetch", nil)
        return
    end

    local filtered = {}
    for _, item in ipairs(st.cloudApps) do
        if matchQuery(cloudHaystack(item), st.cldQuery) then
            table.insert(filtered, item)
        end
    end

    local top, per = 5, math.max(1, (h - 4) - 5 + 1)
    local tot = math.max(1, math.ceil(#filtered / per))
    if st.cldPage > tot then st.cldPage = tot end
    if st.cldPage < 1 then st.cldPage = 1 end

    if #filtered == 0 then
        ui.card(2, 6, w - 2, 3, colors.orange, colors.gray)
        b.setBackgroundColor(colors.gray)
        b.setCursorPos(4, 7) b.setTextColor(colors.white) b.write(ui.clip(ctx.tr("st_src_empty"), w - 5))
        b.setBackgroundColor(colors.black)
        ui.btn(2, 10, ui.center(ctx.tr("st_src_clr"), w - 2), colors.orange, colors.black, "st_cld_clr", nil)
    else
        local s, e = (st.cldPage - 1) * per + 1, math.min(#filtered, st.cldPage * per)
        for i = s, e do
            local item, y = filtered[i], top + (i - s)
            local installed = ctx.apps.get(item.id)
            local okComp, reason = checkCompat(ctx, item)
            local actLbl, actBg, actFg
            if not okComp and reason == "device" then
                actLbl, actBg, actFg = " " .. ctx.tr("st_dev_na_tag") .. " ", colors.red, colors.white
            elseif not okComp then
                actLbl, actBg, actFg = " " .. ctx.tr("st_os_low_tag") .. " ", colors.red, colors.white
            elseif not installed then
                actLbl, actBg, actFg = " " .. ctx.tr("st_install") .. " ", colors.lime, colors.black
            elseif tostring(installed.version) ~= tostring(item.version) then
                actLbl, actBg, actFg = " " .. ctx.tr("st_update") .. " ", colors.yellow, colors.black
            else
                actLbl, actBg, actFg = " " .. ctx.tr("st_got") .. " ", colors.brown, colors.lightGray
            end
            local aw = ui.ulen(actLbl)
            local rowBg = ((i - s) % 2 == 0) and colors.gray or colors.black
            local cTag, cTagCol = appTagInfo(ctx, item)
            local pfx = "[" .. cTag .. "]"
            local pfxW = ui.ulen(pfx)

            b.setCursorPos(2, y) b.setBackgroundColor(cTagCol) b.write(" ")
            b.setBackgroundColor(rowBg) b.write(string.rep(" ", w - 3))
            b.setCursorPos(3, y) b.setTextColor(cTagCol) b.write(pfx)
            b.setTextColor(colors.white)
            b.write(" " .. ui.clip(resolveCloudName(ctx, item), math.max(3, w - aw - pfxW - 4)))
            b.setBackgroundColor(colors.black)
            ui.addHit(2, w - aw - 1, y, y, "st_cld_pick", item)
            ui.btn(w - aw, y, actLbl, actBg, actFg, "st_cld_pick", item)
        end
    end

    if tot > 1 then
        ui.btn(2, h - 3, " < ", st.cldPage > 1 and colors.lightBlue or colors.gray, colors.black, "st_cld_prev", nil)
        ui.btn(6, h - 3, ui.center(ctx.tr("st_refresh"), w - 11), colors.blue, colors.white, "st_fetch", nil)
        ui.btn(w - 3, h - 3, " > ", st.cldPage < tot and colors.lightBlue or colors.gray, colors.black, "st_cld_next", nil)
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
    version = "11.1.0",
    order = 60,
    system = true,
    author = "StealthOS",
    authKey = nil,
    icon = { glyph = "[+]", bg = colors.lightBlue, iconFg = colors.black, titleFg = colors.white, subFg = colors.lightGray },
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
        st.searchCache = {}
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

        local msg = st.status.msg ~= "" and st.status.msg or (st.tab == "check" and not st.diag.tested and ctx.tr("st_chk_wait") or "")
        if msg ~= "" then
            b.setCursorPos(2, h - 1)
            b.setTextColor(st.status.ok and colors.lime or colors.red)
            b.write(ui.clip(msg, w - 2))
        end

        ui.footerBar(colors.gray)
        if inDetail then
            ui.btn(1, h, " " .. ctx.tr("back") .. " ", colors.red, colors.white, "st_det_back", nil)
            local hl = " " .. ctx.tr("home") .. " "
            ui.btn(w - ui.ulen(hl) + 1, h, hl, colors.blue, colors.white, "sys_go_home", nil)
        else
            ui.btn(1, h, " " .. ctx.tr("home") .. " ", colors.red, colors.white, "sys_go_home", nil)
            if st.tab == "local" then
                local cnt = string.format("%d", #ctx.apps.list)
                b.setCursorPos(w - #cnt, h) b.setBackgroundColor(colors.gray) b.setTextColor(colors.lightGray) b.write(cnt)
            elseif st.tab == "cloud" and #st.cloudApps > 0 then
                local cnt = string.format("%d", #st.cloudApps)
                b.setCursorPos(w - #cnt, h) b.setBackgroundColor(colors.gray) b.setTextColor(colors.lightGray) b.write(cnt)
            end
            b.setBackgroundColor(colors.black)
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
        elseif k == "st_loc_clr" then st.locQuery = "" st.locPage = 1 return true
        elseif k == "st_cld_clr" then st.cldQuery = "" st.cldPage = 1 return true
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
            st.searchCache = {}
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
                    st.searchCache = {}
                    st.status = { ok = true, msg = ctx.tr("st_uninst_ok", v) }
                else
                    st.status = { ok = false, msg = tostring(err) }
                end
            end
            return true
        elseif k == "st_fetch" then fetchStore(ctx) return true
        elseif k == "st_dl_app" then installCloudItem(ctx, v) return true
        elseif k == "st_go_os_upd" then ctx.openApp("setting", { openView = "update" }) return true
        elseif k == "st_dev_blocked" then if ctx.playSfx then ctx.playSfx("error") end st.status = { ok = false, msg = ctx.tr("st_dev_na_err") } return true
        elseif k == "st_run_diag" then runDiagnostics(ctx) return true end
        return false
    end,
    onChar = function(ctx, ch)
        if st.selLocalId or st.selCloudItem then return false end
        if (st.tab ~= "local" and st.tab ~= "cloud") or type(ch) ~= "string" or #ch < 1 then return false end
        local b1 = ch:byte(1)
        if not b1 or b1 < 32 then return false end
        if st.tab == "local" then
            if ctx.ui.ulen(st.locQuery) < 18 then
                st.locQuery = st.locQuery .. ch
                st.locPage = 1
                return true
            end
        else
            if ctx.ui.ulen(st.cldQuery) < 18 then
                st.cldQuery = st.cldQuery .. ch
                st.cldPage = 1
                return true
            end
        end
        return false
    end,
    onKey = function(ctx, key)
        if st.selLocalId or st.selCloudItem then
            if key == keys.escape then st.selLocalId, st.selCloudItem, st.detailScroll = nil, nil, 0 return true end
            return false
        end
        if st.tab == "local" then
            if key == keys.backspace and #st.locQuery > 0 then
                local chs = ctx.ui.uchars(st.locQuery)
                if #chs > 0 then table.remove(chs) st.locQuery = table.concat(chs) st.locPage = 1 end
                return true
            elseif key == keys.escape and #st.locQuery > 0 then
                st.locQuery = "" st.locPage = 1 return true
            end
        elseif st.tab == "cloud" then
            if key == keys.backspace and #st.cldQuery > 0 then
                local chs = ctx.ui.uchars(st.cldQuery)
                if #chs > 0 then table.remove(chs) st.cldQuery = table.concat(chs) st.cldPage = 1 end
                return true
            elseif key == keys.escape and #st.cldQuery > 0 then
                st.cldQuery = "" st.cldPage = 1 return true
            end
        end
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
