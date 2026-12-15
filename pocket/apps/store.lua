-- ==========================================
-- Stealth OS App: 应用商店与云端配置 (/apps/store.lua)
-- 负责：查看/热重载/卸载插件、连接 Cloudflare 拉取商店清单与一键安装、公网连通性测试
-- ==========================================

local st = {
    tab = "local",      -- "local" | "cloud" | "url"
    locPage = 1,
    cldPage = 1,
    selLocalId = nil,
    confirmUn = nil,
    confirmUntil = 0,
    cloudApps = {},
    urlInput = "",
    status = { ok = true, msg = "" }
}

local function renderTabs(ctx)
    local ui = ctx.ui
    local w = ui.w
    local tw3 = math.floor((w - 4) / 3)
    for i, tb in ipairs({
        { "local", ctx.tr("st_tab_loc"), colors.cyan, colors.black },
        { "cloud", ctx.tr("st_tab_cld"), colors.lime, colors.black },
        { "url",   ctx.tr("st_tab_url"), colors.orange, colors.black }
    }) do
        local on = (st.tab == tb[1])
        ui.btn(2 + (i - 1) * (tw3 + 1), 2, ui.center(tb[2], tw3), on and tb[3] or colors.gray, on and tb[4] or colors.white, "st_tab", tb[1])
    end
end

local function renderLocal(ctx)
    local ui = ctx.ui
    local b, w, h = ui.buf, ui.w, ui.h

    if st.selLocalId then
        local app = ctx.apps.get(st.selLocalId)
        if not app then
            st.selLocalId = nil
        else
            local okT, tStr = pcall(app.title, ctx)
            b.setCursorPos(2, 4) b.setTextColor(colors.yellow) b.write(ui.clip((okT and tStr) or app.id, w - 2))
            b.setCursorPos(2, 5) b.setTextColor(colors.lightGray) b.write("ID: " .. app.id)
            b.setCursorPos(2, 6) b.setTextColor(colors.cyan) b.write("Ver: v" .. tostring(app.version or "1.0"))
            b.setCursorPos(2, 7) b.setTextColor(colors.lightGray) b.write(ui.clip(tostring(app._file or ""), w - 2))

            if app.system then
                b.setCursorPos(2, 10) b.setTextColor(colors.gray) b.write(ui.clip(ctx.tr("st_sys_prot"), w - 2))
            else
                local cf = (st.confirmUn == app.id)
                ui.btn(2, 10, ui.center(ctx.tr(cf and "st_cfm_un" or "st_uninst"), w - 2),
                    cf and colors.yellow or colors.red, cf and colors.black or colors.white, "st_uninst", app.id)
            end
            ui.btn(2, 13, ui.center(ctx.tr("back"), w - 2), colors.blue, colors.white, "st_loc_back", nil)
            return
        end
    end

    local list = ctx.apps.list
    local top, per = 4, math.max(1, (h - 4) - 4 + 1)
    local tot = math.max(1, math.ceil(#list / per))
    if st.locPage > tot then st.locPage = tot end
    if st.locPage < 1 then st.locPage = 1 end

    local s, e = (st.locPage - 1) * per + 1, math.min(#list, st.locPage * per)
    for i = s, e do
        local app, y = list[i], top + (i - s)
        local okT, tStr = pcall(app.title, ctx)
        local tag = app.system and ctx.tr("st_sys") or ctx.tr("st_3rd")
        local ver = "v" .. tostring(app.version or "1.0")
        b.setCursorPos(1, y)
        b.setTextColor(app.system and colors.cyan or colors.lime)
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

local function renderCloud(ctx)
    local ui = ctx.ui
    local b, w, h = ui.buf, ui.w, ui.h

    if not ctx.net.httpEnabled() then
        b.setCursorPos(2, 5) b.setTextColor(colors.red) b.write(ui.clip(ctx.tr("st_no_http"), w - 2))
        return
    end
    if not ctx.cfg.cloudUrl or ctx.cfg.cloudUrl == "" then
        b.setCursorPos(2, 5) b.setTextColor(colors.yellow) b.write(ui.clip(ctx.tr("st_no_url"), w - 2))
        ui.btn(2, 8, ui.center("-> " .. ctx.tr("st_tab_url"), w - 2), colors.orange, colors.black, "st_tab", "url")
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
        b.setCursorPos(1, y) b.setTextColor(colors.white)
        b.write(ui.clip(tostring(item.name or item.id), w - aw - 1))
        ui.btn(w - aw + 1, y, actLbl, actBg, actFg, "st_dl_app", item)
    end

    if tot > 1 then
        ui.btn(1, h - 3, " < ", st.cldPage > 1 and colors.lightBlue or colors.gray, colors.black, "st_cld_prev", nil)
        ui.btn(5, h - 3, ui.center(ctx.tr("st_refresh"), w - 9), colors.blue, colors.white, "st_fetch", nil)
        ui.btn(w - 2, h - 3, " > ", st.cldPage < tot and colors.lightBlue or colors.gray, colors.black, "st_cld_next", nil)
    else
        ui.btn(2, h - 3, ui.center(ctx.tr("st_refresh"), w - 2), colors.blue, colors.white, "st_fetch", nil)
    end
end

local function renderUrl(ctx)
    local ui = ctx.ui
    local b, w = ui.buf, ui.w

    b.setCursorPos(2, 4) b.setTextColor(colors.yellow) b.write(ui.clip(ctx.tr("st_url_hint"), w - 2))
    local boxW = w - 2
    local txt = st.urlInput
    if ui.ulen(txt) > boxW - 2 then
        txt = ".." .. txt:sub(-(boxW - 4))
    end
    local line = " " .. txt .. "_"
    b.setCursorPos(2, 5) b.setBackgroundColor(colors.gray) b.setTextColor(colors.white)
    b.write(line .. string.rep(" ", math.max(0, boxW - ui.ulen(line))))
    b.setBackgroundColor(colors.black)

    b.setCursorPos(2, 6) b.setTextColor(colors.gray) b.write(ui.clip("e.g. https://os.xxx.com", w - 2))

    local bw = math.floor((w - 3) / 2)
    ui.btn(2,      8, ui.center(ctx.tr("clr"), bw),  colors.orange, colors.black, "st_url_clr", nil)
    ui.btn(3 + bw, 8, ui.center(ctx.tr("save"), bw), colors.lime,   colors.black, "st_url_save", nil)

    ui.btn(2, 10, ui.center("https://", w - 2), colors.gray, colors.white, "st_url_https", nil)
    ui.btn(2, 12, ui.center(ctx.tr("st_test_btn"), w - 2), colors.cyan, colors.black, "st_test", nil)
end

local function fetchStore(ctx)
    if not ctx.net.httpEnabled() then
        st.status = { ok = false, msg = ctx.tr("st_no_http") }
        return
    end
    local base = ctx.net.cleanBaseUrl(ctx.cfg.cloudUrl)
    if base == "" then
        st.status = { ok = false, msg = ctx.tr("st_no_url") }
        return
    end
    st.status = { ok = true, msg = ctx.tr("st_fetching") }
    ctx.redraw()

    local ok, _, data = ctx.net.httpGetJson(base .. "/store/index.json")
    if not ok then
        st.status = { ok = false, msg = ctx.tr("st_fetch_err", tostring(data)) }
        return
    end
    if type(data.apps) ~= "table" then
        st.status = { ok = false, msg = ctx.tr("st_bad_json") }
        return
    end
    st.cloudApps = data.apps
    st.cldPage = 1
    st.status = { ok = true, msg = string.format("OK (%d)", #st.cloudApps) }
end

return {
    id = "store",
    version = "10.0.0",
    order = 60,
    system = true,
    authKey = nil, -- 所有已激活设备均可访问
    icon = { glyph = "[+]", bg = colors.lightBlue, iconFg = colors.white, titleFg = colors.black, subFg = colors.white },
    title = function(ctx) return ctx.tr("app_store") end,
    subtitle = function(ctx) return ctx.tr("sub_store") end,
    serverMode = function() return "desktop", nil end,
    onOpen = function(ctx)
        st.tab = "local"
        st.selLocalId = nil
        st.confirmUn = nil
        st.urlInput = (ctx.cfg.cloudUrl and ctx.cfg.cloudUrl ~= "") and ctx.cfg.cloudUrl or "https://api.stealthos.tech"
        st.status = { ok = true, msg = "" }
    end,
    render = function(ctx)
        local ui = ctx.ui
        local b, w, h = ui.buf, ui.w, ui.h
        if st.confirmUn and ctx.now() > st.confirmUntil then st.confirmUn = nil end

        ui.header(ctx, ctx.tr("st_title"), colors.lightBlue, colors.black, true)
        renderTabs(ctx)

        if st.tab == "local" then renderLocal(ctx)
        elseif st.tab == "cloud" then renderCloud(ctx)
        else renderUrl(ctx) end

        b.setCursorPos(1, h - 1)
        b.setTextColor(st.status.ok and colors.lime or colors.red)
        b.write(ui.clip(st.status.msg or "", w))

        ui.footerBar(colors.gray)
        ui.btn(1, h, " " .. ctx.tr("home") .. " ", colors.red, colors.white, "sys_go_home", nil)
    end,
    onClick = function(ctx, hb)
        local k, v = hb.kind, hb.val
        if k == "st_tab" then
            st.tab, st.selLocalId, st.confirmUn = v, nil, nil
            if v == "url" then st.urlInput = (ctx.cfg.cloudUrl and ctx.cfg.cloudUrl ~= "") and ctx.cfg.cloudUrl or "https://api.stealthos.tech" end
            if v == "cloud" and #st.cloudApps == 0 and ctx.cfg.cloudUrl ~= "" then
                fetchStore(ctx)
            end
            return true
        elseif k == "st_loc_pick" then st.selLocalId, st.confirmUn = v, nil return true
        elseif k == "st_loc_back" then st.selLocalId, st.confirmUn = nil, nil return true
        elseif k == "st_loc_prev" then st.locPage = math.max(1, st.locPage - 1) return true
        elseif k == "st_loc_next" then st.locPage = st.locPage + 1 return true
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
        elseif k == "st_cld_prev" then st.cldPage = math.max(1, st.cldPage - 1) return true
        elseif k == "st_cld_next" then st.cldPage = st.cldPage + 1 return true
        elseif k == "st_fetch" then
            fetchStore(ctx)
            return true
        elseif k == "st_dl_app" then
            local url = tostring(v.url or "")
            if not url:find("^https?://") then
                local base = ctx.net.cleanBaseUrl(ctx.cfg.cloudUrl)
                url = base .. "/" .. url:gsub("^/+", "")
            end
            st.status = { ok = true, msg = ctx.tr("st_dl_ing", v.id) }
            ctx.redraw()
            local ok, _, body = ctx.net.httpGet(url)
            if not ok then
                st.status = { ok = false, msg = ctx.tr("st_dl_err", tostring(body)) }
                return true
            end
            local iok, ierr = ctx.apps.installCode(v.id, body)
            if iok then
                st.status = { ok = true, msg = ctx.tr("st_dl_ok", v.id) }
            else
                st.status = { ok = false, msg = ctx.tr("st_dl_err", tostring(ierr)) }
            end
            return true
        elseif k == "st_url_clr" then st.urlInput = "" return true
        elseif k == "st_url_https" then
            if not st.urlInput:find("^https?://") then st.urlInput = "https://" .. st.urlInput end
            return true
        elseif k == "st_url_save" then
            ctx.cfg.cloudUrl = ctx.net.cleanBaseUrl(st.urlInput)
            st.urlInput = ctx.cfg.cloudUrl
            ctx.saveCfg()
            st.status = { ok = true, msg = ctx.tr("st_url_saved") }
            return true
        elseif k == "st_test" then
            if not ctx.net.httpEnabled() then
                st.status = { ok = false, msg = ctx.tr("st_no_http") }
                return true
            end
            local base = ctx.net.cleanBaseUrl(st.urlInput)
            local target = (base ~= "") and (base .. "/health") or "https://api.frankfurter.app/latest"
            st.status = { ok = true, msg = ctx.tr("st_testing") }
            ctx.redraw()
            local ok, code, err, ms = ctx.net.httpGet(target)
            if ok then
                st.status = { ok = true, msg = ctx.tr("st_test_ok", code, ms) }
            else
                st.status = { ok = false, msg = ctx.tr("st_test_fail", tostring(err)) }
            end
            return true
        end
        return false
    end,
    onChar = function(_, ch)
        if st.tab == "url" and ch:match("^[%w%-%._~:/%?#@!$&'%(%)%*%+,;=]$") and #st.urlInput < 64 then
            st.urlInput = st.urlInput .. ch
            return true
        end
        return false
    end,
    onKey = function(ctx, key)
        if st.tab == "url" then
            if key == keys.backspace and #st.urlInput > 0 then
                st.urlInput = st.urlInput:sub(1, -2)
                return true
            elseif key == keys.enter then
                ctx.cfg.cloudUrl = ctx.net.cleanBaseUrl(st.urlInput)
                st.urlInput = ctx.cfg.cloudUrl
                ctx.saveCfg()
                st.status = { ok = true, msg = ctx.tr("st_url_saved") }
                return true
            end
        end
        return false
    end,
    onScroll = function(_, dir)
        if st.tab == "local" and not st.selLocalId then st.locPage = math.max(1, st.locPage + dir) return true
        elseif st.tab == "cloud" then st.cldPage = math.max(1, st.cldPage + dir) return true end
        return false
    end
}
