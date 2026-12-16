-- ==========================================
-- Stealth OS App: 数据包管理与重载 (/apps/datapack.lua)
-- ==========================================

local st = {
    view = "list",
    filter = "all",
    page = 1,
    selectedId = nil,
    packs = {},
    enabledCount = 0,
    confirmId = nil,
    confirmUntil = 0,
    status = { ok = true, msg = "" }
}

return {
    id = "datapack",
    version = "10.2.0",
    author = "StealthOS",
    description = function(ctx) return ctx.tr("desc_datapack") end,
    localOnly = true,
    order = 40,
    system = true,
    authKey = "datapack",
    icon = { glyph = "ZIP", bg = colors.purple, iconFg = colors.magenta, titleFg = colors.white, subFg = colors.lightGray },
    title = function(ctx) return ctx.tr("app_datapack") end,
    subtitle = function(ctx) return ctx.tr("sub_dp") end,
    serverMode = function() return "datapack", nil end,
    onOpen = function()
        st.view, st.selectedId, st.confirmId = "list", nil, nil
    end,
    onPacket = function(_, p)
        if p.type == "datapack" then
            st.packs = p.packs or {}
            st.enabledCount = p.enabledCount or 0
        elseif p.type == "dp_res" then
            st.status = { ok = p.ok, msg = p.msg or "" }
        end
    end,
    render = function(ctx)
        local ui = ctx.ui
        local b, w, h = ui.buf, ui.w, ui.h
        local sigOk = ctx.net.sigInfo()
        if st.confirmId and ctx.now() > st.confirmUntil then st.confirmId = nil end

        local tt = (st.view == "detail") and ctx.tr("dp_detail") or ctx.tr("dp_title", st.enabledCount, #st.packs)
        ui.header(ctx, tt, sigOk and colors.purple or colors.gray, colors.white, true)
        if not sigOk then
            b.setCursorPos(2, 4) b.setTextColor(colors.yellow) b.write(ctx.tr("p_siglost"))
            ui.footerBar(colors.gray)
            ui.btn(1, h, " " .. ctx.tr("home") .. " ", colors.red, colors.white, "sys_go_home", nil)
            return
        end

        if st.view == "detail" then
            local pack = nil
            for _, p in ipairs(st.packs) do if p.id == st.selectedId then pack = p break end end
            if not pack then
                b.setCursorPos(2, 4) b.setTextColor(colors.red) b.write(ctx.tr("dp_notfound"))
            else
                local ls = {}
                ui.pushWrapped(ls, "", pack.name, colors.yellow, w - 2)
                ui.pushWrapped(ls, "ID: ", pack.id, colors.lightGray, w - 2)
                ui.pushWrapped(ls, ctx.tr("dp_type"), ctx.tr("dp_src_" .. (pack.src or "other")), colors.cyan, w - 2)
                ui.pushWrapped(ls, ctx.tr("dp_stat"), pack.enabled and ctx.tr("dp_st_on", pack.order or 0) or ctx.tr("dp_st_off"), pack.enabled and colors.lime or colors.red, w - 2)
                local y = 2
                for i = 1, math.min(8, #ls) do b.setCursorPos(2, y) b.setTextColor(ls[i].color) b.write(ui.clip(ls[i].text, w - 2)) y = y + 1 end
                local by, bw = math.max(y + 1, 11), w - 2
                if pack.enabled then
                    local cf = (st.confirmId == pack.id)
                    ui.btn(2, by, ui.center(ctx.tr(cf and "dp_cfm" or "dp_dis"), bw), cf and colors.yellow or colors.red, cf and colors.black or colors.white, "dp_toggle", { id = pack.id, enable = false, risky = (pack.src == "vanilla" or pack.src == "mod") })
                else
                    ui.btn(2, by, ui.center(ctx.tr("dp_en"), bw), colors.lime, colors.black, "dp_toggle", { id = pack.id, enable = true, risky = false })
                end
                ui.btn(2, by + 2, ui.center(ctx.tr("dp_reload_btn"), bw), colors.orange, colors.black, "dp_reload", nil)
                local fb = {}
                ui.pushWrapped(fb, "", st.status.msg or "", st.status.ok and colors.lime or colors.red, w - 2)
                for i = 1, math.min(2, #fb) do b.setCursorPos(2, h - 3 + i) b.setTextColor(fb[i].color) b.write(ui.clip(fb[i].text, w - 2)) end
            end
            ui.footerBar(colors.gray)
            ui.btn(1, h, " " .. ctx.tr("back") .. " ", colors.red, colors.white, "dp_back", nil)
            local hl = " " .. ctx.tr("home") .. " "
            ui.btn(w - ui.ulen(hl) + 1, h, hl, colors.blue, colors.white, "sys_go_home", nil)
            return
        end

        local fw = math.floor((w - 5) / 4)
        for i, f in ipairs({
            { "file", ctx.tr("dp_file"), colors.cyan, colors.black },
            { "all", ctx.tr("dp_all"), colors.purple, colors.white },
            { "on", ctx.tr("on"), colors.lime, colors.black },
            { "off", ctx.tr("off"), colors.red, colors.white }
        }) do
            local on = (st.filter == f[1])
            ui.btn(2 + (i - 1) * (fw + 1), 2, ui.center(f[2], fw), on and f[3] or colors.gray, on and f[4] or colors.white, "dp_filter", f[1])
        end

        local filt = {}
        for _, p in ipairs(st.packs) do
            if st.filter == "all" or (st.filter == "file" and p.src == "file") or (st.filter == "on" and p.enabled) or (st.filter == "off" and not p.enabled) then
                table.insert(filt, p)
            end
        end
        local top, per = 3, math.max(1, (h - 3) - 3 + 1)
        local tot = math.max(1, math.ceil(#filt / per))
        if st.page > tot then st.page = tot end
        if st.page < 1 then st.page = 1 end

        if #filt == 0 then
            b.setCursorPos(2, 5) b.setTextColor(colors.gray) b.write(ctx.tr("dp_empty"))
        else
            local s, e = (st.page - 1) * per + 1, math.min(#filt, st.page * per)
            for i = s, e do
                local p, y = filt[i], top + (i - s)
                b.setCursorPos(1, y) b.setTextColor(p.enabled and colors.lime or colors.red) b.write(p.enabled and "[+] " or "[-] ")
                b.setTextColor((p.src == "file") and colors.yellow or (p.enabled and colors.white or colors.lightGray))
                b.write(ui.clip(p.name, w - 4))
                ui.addHit(1, w, y, y, "dp_open", p.id)
            end
        end
        b.setCursorPos(1, h - 2) b.setTextColor(st.status.ok and colors.lime or colors.red) b.write(ui.clip(st.status.msg or "", w))
        if tot > 1 then
            local pl, nl = " " .. ctx.tr("prev") .. " ", " " .. ctx.tr("next") .. " "
            ui.btn(1, h - 1, pl, st.page > 1 and colors.lightBlue or colors.gray, colors.black, "dp_prev", nil)
            local pg = string.format("%d/%d", st.page, tot)
            b.setCursorPos(math.floor((w - #pg) / 2) + 1, h - 1) b.setTextColor(colors.white) b.write(pg)
            ui.btn(w - ui.ulen(nl) + 1, h - 1, nl, st.page < tot and colors.lightBlue or colors.gray, colors.black, "dp_next", nil)
        else
            b.setCursorPos(1, h - 1) b.setTextColor(colors.gray) b.write(ui.clip(ctx.tr("dp_hint"), w))
        end
        ui.footerBar(colors.gray)
        ui.btn(1, h, " " .. ctx.tr("home") .. " ", colors.red, colors.white, "sys_go_home", nil)
        local rl = " " .. ctx.tr("dp_reload") .. " "
        ui.btn(w - ui.ulen(rl) + 1, h, rl, colors.orange, colors.black, "dp_reload", nil)
    end,
    onClick = function(ctx, hb)
        local k, v = hb.kind, hb.val
        if k == "dp_filter" then st.filter, st.page = v, 1 return true
        elseif k == "dp_open" then st.selectedId, st.view, st.confirmId, st.status = v, "detail", nil, { ok = true, msg = "" } return true
        elseif k == "dp_back" then st.view, st.selectedId, st.confirmId = "list", nil, nil return true
        elseif k == "dp_toggle" then
            if (not v.enable) and v.risky and st.confirmId ~= v.id then
                st.confirmId, st.confirmUntil = v.id, ctx.now() + 3.0
                st.status = { ok = false, msg = ctx.tr("p_tap_cfm") }
            else
                st.confirmId = nil st.status = { ok = true, msg = ctx.tr("busy") }
                ctx.net.send({ type = "dp_toggle", id = v.id, enable = v.enable })
            end
            return true
        elseif k == "dp_reload" then st.status = { ok = true, msg = ctx.tr("busy") } ctx.net.send({ type = "dp_reload" }) return true
        elseif k == "dp_prev" then st.page = math.max(1, st.page - 1) return true
        elseif k == "dp_next" then st.page = st.page + 1 return true end
        return false
    end,
    onScroll = function(_, dir)
        if st.view == "list" then st.page = math.max(1, st.page + dir) return true end
        return false
    end
}
