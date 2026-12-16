-- ==========================================
-- Stealth OS App: 游戏规则开关 (/apps/rules.lua)
-- ==========================================

local RULES = {
    "keepInventory", "sendCommandFeedback", "commandBlockOutput",
    "doDaylightCycle", "doWeatherCycle", "mobGriefing",
    "doMobSpawning", "doFireTick", "doImmediateRespawn",
    "fallDamage", "doInsomnia", "showDeathMessages"
}

local st = {
    page = 1,
    states = {},
    status = { ok = true, msg = "" }
}

return {
    id = "rules",
    version = "10.2.0",
    author = "StealthOS",
    description = function(ctx) return ctx.tr("desc_rules") end,
    localOnly = true,
    order = 30,
    system = true,
    authKey = "rules",
    icon = { glyph = "[#]", bg = colors.green, iconFg = colors.lime, titleFg = colors.white, subFg = colors.lightGray },
    title = function(ctx) return ctx.tr("app_rules") end,
    subtitle = function(ctx) return ctx.tr("sub_rules") end,
    serverMode = function() return "rules", nil end,
    onPacket = function(ctx, p)
        if p.type == "rules" then
            st.states = p.rules or {}
        elseif p.type == "rule_res" then
            if p.ok and p.rule and (not p.msg or p.msg == "") then
                st.status = { ok = true, msg = ctx.tr("gr_" .. p.rule) .. " -> " .. ctx.tr(p.value and "on" or "off") }
            else
                st.status = { ok = p.ok, msg = p.msg or "" }
            end
        end
    end,
    render = function(ctx)
        local ui = ctx.ui
        local b, w, h = ui.buf, ui.w, ui.h
        local sigOk, tot = ctx.net.sigInfo(), 1
        ui.header(ctx, ctx.tr("r_title"), sigOk and colors.green or colors.gray, colors.white, true)
        if not sigOk then
            b.setCursorPos(2, 4) b.setTextColor(colors.yellow) b.write(ctx.tr("p_siglost"))
        else
            local top, per = 2, math.max(1, (h - 3) - 2 + 1)
            tot = math.max(1, math.ceil(#RULES / per))
            if st.page > tot then st.page = tot end
            if st.page < 1 then st.page = 1 end
            local s, e = (st.page - 1) * per + 1, math.min(#RULES, st.page * per)
            for i = s, e do
                local r, y = RULES[i], top + (i - s)
                local v = st.states[r]
                local lbl, bg, fg = " ... ", colors.gray, colors.lightGray
                if v == true then lbl, bg, fg = " " .. ctx.tr("on") .. " ", colors.lime, colors.black
                elseif v == false then lbl, bg, fg = " " .. ctx.tr("off") .. " ", colors.red, colors.white end
                local lw = ui.ulen(lbl)
                b.setCursorPos(1, y) b.setTextColor(colors.white) b.write(ui.clip(ctx.tr("gr_" .. r), w - lw - 1))
                b.setCursorPos(w - lw + 1, y) b.setBackgroundColor(bg) b.setTextColor(fg) b.write(lbl)
                b.setBackgroundColor(colors.black)
                ui.addHit(1, w, y, y, "toggle_rule", r)
            end
            b.setCursorPos(1, h - 1) b.setTextColor(st.status.ok and colors.lime or colors.red)
            b.write(ui.clip(st.status.msg ~= "" and st.status.msg or ctx.tr("r_hint"), w))
        end
        ui.footerBar(colors.gray)
        ui.btn(1, h, " " .. ctx.tr("home") .. " ", colors.red, colors.white, "sys_go_home", nil)
        if tot > 1 then
            local pg = string.format("%d/%d", st.page, tot)
            ui.btn(w - 2, h, " > ", st.page < tot and colors.lightBlue or colors.gray, colors.black, "rule_next", nil)
            b.setCursorPos(w - 3 - #pg, h) b.setBackgroundColor(colors.gray) b.setTextColor(colors.white) b.write(pg)
            ui.btn(w - 7 - #pg, h, " < ", st.page > 1 and colors.lightBlue or colors.gray, colors.black, "rule_prev", nil)
        end
    end,
    onClick = function(ctx, hb)
        if hb.kind == "toggle_rule" then
            local nv = not (st.states[hb.val] == true)
            st.states[hb.val] = nv
            st.status = { ok = true, msg = ctx.tr("gr_" .. hb.val) .. " -> " .. ctx.tr(nv and "on" or "off") }
            ctx.net.send({ type = "toggle_rule", rule = hb.val, value = nv })
            return true
        elseif hb.kind == "rule_prev" then st.page = math.max(1, st.page - 1) return true
        elseif hb.kind == "rule_next" then st.page = st.page + 1 return true end
        return false
    end,
    onScroll = function(_, dir)
        st.page = math.max(1, st.page + dir)
        return true
    end
}
