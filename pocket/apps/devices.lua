-- ==========================================
-- Stealth OS App: Master 多设备审批台 (/apps/devices.lua)
-- 仅 Master (Bingkler) 可见与使用
-- ==========================================

local PERM_APPS = { "player", "world", "rules", "datapack", "waypoints", "setting" }

local st = {
    view = "list",
    page = 1,
    selId = nil,
    draftApps = nil,
    confirmId = nil,
    confirmUntil = 0,
    list = {},
    status = { ok = true, msg = "" }
}

return {
    id = "devices",
    version = "10.7.0",
    author = "StealthOS",
    description = function(ctx) return ctx.tr("desc_devices") end,
    localOnly = true,
    order = 70,
    system = true,
    masterOnly = true,
    showOnDesktop = true,
    icon = { glyph = "[M]", bg = colors.purple, iconFg = colors.yellow, titleFg = colors.white, subFg = colors.lightGray },
    title = function(ctx) return ctx.tr("app_devices") end,
    subtitle = function(ctx)
        local pc = ctx.desktopInfo.pendingCount or 0
        return pc > 0 and ctx.tr("req_badge", pc) or ctx.tr("sub_dev")
    end,
    serverMode = function() return "devices", nil end,
    onOpen = function()
        st.view, st.selId, st.draftApps, st.confirmId = "list", nil, nil, nil
    end,
    onPacket = function(_, p)
        if p.type == "devices" then st.list = p.devices or {}
        elseif p.type == "dev_res" then st.status = { ok = p.ok, msg = p.msg or "" } end
    end,
    render = function(ctx)
        local ui = ctx.ui
        local b, w, h = ui.buf, ui.w, ui.h
        if st.confirmId and ctx.now() > st.confirmUntil then st.confirmId = nil end

        if st.view == "detail" then
            local dev = nil
            for _, d in ipairs(st.list) do if d.id == st.selId then dev = d break end end
            ui.header(ctx, " #" .. tostring(st.selId or "?"), colors.purple, colors.white, true)
            if not dev then
                b.setCursorPos(2, 4) b.setTextColor(colors.red) b.write(ctx.tr("dev_notfound"))
            else
                b.setCursorPos(2, 2) b.setTextColor(colors.yellow) b.write(ui.clip(ctx.tr("owner_lbl") .. dev.owner, w - 2))
                local stCol = (dev.status == "active") and colors.lime or ((dev.status == "pending") and colors.orange or colors.red)
                b.setCursorPos(2, 3) b.setTextColor(stCol) b.write(ctx.tr("st_" .. dev.status))
                b.setCursorPos(2, 4) b.setTextColor(colors.lightBlue) b.write(ctx.tr("dev_apps"))

                local apps = st.draftApps or dev.apps
                for idx, aid in ipairs(PERM_APPS) do
                    local y = 4 + idx
                    local on = (apps[aid] == true)
                    local lbl = on and (" " .. ctx.tr("on") .. " ") or (" " .. ctx.tr("off") .. " ")
                    local lw = ui.ulen(lbl)
                    b.setCursorPos(2, y) b.setTextColor(colors.white) b.write(ui.clip(ctx.tr("app_" .. aid), w - lw - 3))
                    b.setCursorPos(w - lw + 1, y) b.setBackgroundColor(on and colors.lime or colors.red)
                    b.setTextColor(on and colors.black or colors.white) b.write(lbl)
                    b.setBackgroundColor(colors.black)
                    ui.addHit(1, w, y, y, "dev_app_tog", aid)
                end

                ui.btn(2, 12, ui.center(ctx.tr("dev_save"), w - 2), colors.lime, colors.black, "dev_save", dev.id)
                if dev.id ~= os.getComputerID() then
                    local cf = (st.confirmId == dev.id)
                    local lbl = (dev.status == "rejected") and ctx.tr(cf and "dev_cfm_del" or "dev_del") or ctx.tr(cf and "dev_cfm_rej" or "dev_rej")
                    ui.btn(2, 14, ui.center(lbl, w - 2), cf and colors.yellow or colors.red,
                        cf and colors.black or colors.white, (dev.status == "rejected") and "dev_del" or "dev_rej", dev.id)
                end

                local fb = {}
                ui.pushWrapped(fb, "", st.status.msg ~= "" and st.status.msg or ctx.tr("dev_hint"), st.status.ok and colors.lime or colors.red, w - 2)
                for i = 1, math.min(2, #fb) do b.setCursorPos(2, 16 + i) b.setTextColor(fb[i].color) b.write(ui.clip(fb[i].text, w - 2)) end
            end
            ui.footerBar(colors.gray)
            ui.btn(1, h, " " .. ctx.tr("back") .. " ", colors.red, colors.white, "dev_back", nil)
            local hl = " " .. ctx.tr("home") .. " "
            ui.btn(w - ui.ulen(hl) + 1, h, hl, colors.blue, colors.white, "sys_go_home", nil)
            return
        end

        ui.header(ctx, ctx.tr("dev_title", #st.list), colors.purple, colors.white, true)
        local top, per = 2, math.max(1, (h - 3) - 2 + 1)
        local tot = math.max(1, math.ceil(#st.list / per))
        if st.page > tot then st.page = tot end
        if st.page < 1 then st.page = 1 end

        if #st.list == 0 then
            b.setCursorPos(2, 4) b.setTextColor(colors.gray) b.write(ctx.tr("dev_empty"))
        else
            local s, e = (st.page - 1) * per + 1, math.min(#st.list, st.page * per)
            for i = s, e do
                local d, y = st.list[i], top + (i - s)
                local tag = (d.status == "pending") and "[?] " or ((d.status == "active") and "[+] " or "[-] ")
                local col = (d.status == "pending") and colors.yellow or ((d.status == "active") and colors.lime or colors.red)
                b.setCursorPos(1, y) b.setTextColor(col) b.write(tag)
                b.setTextColor(colors.white) b.write(ui.clip(string.format("#%d %s", d.id, d.owner), w - 4))
                ui.addHit(1, w, y, y, "dev_open", d.id)
            end
        end
        b.setCursorPos(1, h - 1) b.setTextColor(st.status.ok and colors.lime or colors.red) b.write(ui.clip(st.status.msg or "", w))
        ui.footerBar(colors.gray)
        ui.btn(1, h, " " .. ctx.tr("home") .. " ", colors.red, colors.white, "sys_go_home", nil)
        if tot > 1 then
            local pg = string.format("%d/%d", st.page, tot)
            ui.btn(w - 2, h, " > ", st.page < tot and colors.lightBlue or colors.gray, colors.black, "dev_next", nil)
            b.setCursorPos(w - 3 - #pg, h) b.setBackgroundColor(colors.gray) b.setTextColor(colors.white) b.write(pg)
            ui.btn(w - 7 - #pg, h, " < ", st.page > 1 and colors.lightBlue or colors.gray, colors.black, "dev_prev", nil)
        end
    end,
    onClick = function(ctx, hb)
        local k, v = hb.kind, hb.val
        if k == "dev_open" then
            st.selId, st.view, st.confirmId, st.draftApps = v, "detail", nil, {}
            for _, d in ipairs(st.list) do
                if d.id == v then for _, aid in ipairs(PERM_APPS) do st.draftApps[aid] = (d.apps[aid] == true) end break end
            end
            st.status = { ok = true, msg = "" }
            return true
        elseif k == "dev_back" then st.view, st.selId, st.confirmId = "list", nil, nil return true
        elseif k == "dev_prev" then st.page = math.max(1, st.page - 1) return true
        elseif k == "dev_next" then st.page = st.page + 1 return true
        elseif k == "dev_app_tog" then if st.draftApps then st.draftApps[v] = not (st.draftApps[v] == true) end return true
        elseif k == "dev_save" then
            st.status = { ok = true, msg = ctx.tr("dev_saving") }
            ctx.net.send({ type = "dev_approve", targetId = v, apps = st.draftApps })
            return true
        elseif k == "dev_rej" or k == "dev_del" then
            if st.confirmId ~= v then
                st.confirmId, st.confirmUntil = v, ctx.now() + 3.0
                st.status = { ok = false, msg = ctx.tr("p_tap_cfm") }
            else
                st.confirmId = nil
                ctx.net.send({ type = (k == "dev_del") and "dev_delete" or "dev_reject", targetId = v })
                if k == "dev_del" then st.view, st.selId = "list", nil end
            end
            return true
        end
        return false
    end,
    onScroll = function(_, dir)
        if st.view == "list" then st.page = math.max(1, st.page + dir) return true end
        return false
    end
}
