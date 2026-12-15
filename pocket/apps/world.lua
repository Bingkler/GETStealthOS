-- ==========================================
-- Stealth OS App: 世界控制 (/apps/world.lua)
-- ==========================================

local st = {
    info = { daytime = 0, day = 0, difficulty = "?" },
    status = { ok = true, msg = "" }
}

return {
    id = "world",
    version = "10.2.0",
    author = "StealthOS",
    description = function(ctx) return ctx.tr("desc_world") end,
    localOnly = true,
    order = 20,
    system = true,
    authKey = "world",
    icon = { glyph = "\\*/", bg = colors.orange, iconFg = colors.yellow, titleFg = colors.black, subFg = colors.white },
    title = function(ctx) return ctx.tr("app_world") end,
    subtitle = function(ctx)
        local ok = ctx.net.sigInfo()
        return ok and ctx.clock(ctx.desktopInfo.daytime) or "--:--"
    end,
    serverMode = function() return "world", nil end,
    onPacket = function(_, p)
        if p.type == "world" then st.info = p
        elseif p.type == "world_res" then st.status = { ok = p.ok, msg = p.msg or "" } end
    end,
    render = function(ctx)
        local ui = ctx.ui
        local b, w, h = ui.buf, ui.w, ui.h
        local sigOk = ctx.net.sigInfo()
        ui.header(ctx, ctx.tr("w_title"), sigOk and colors.orange or colors.gray, sigOk and colors.black or colors.white, true)
        if not sigOk then
            b.setCursorPos(2, 4) b.setTextColor(colors.yellow) b.write(ctx.tr("p_siglost"))
        else
            local dk = "df_" .. tostring(st.info.difficulty or "")
            local dict = ctx.lang.DICT[ctx.cfg.lang] or {}
            local dStr = dict[dk] and ctx.tr(dk) or tostring(st.info.difficulty or "?")
            b.setCursorPos(1, 2) b.setTextColor(colors.white)
            b.write(ui.clip(string.format("%s | %s | %s", ctx.tr("w_day", st.info.day or 0), ctx.clock(st.info.daytime), dStr), w))

            b.setCursorPos(1, 4) b.setTextColor(colors.yellow) b.write(ctx.tr("w_time"))
            local tw4 = math.floor((w - 5) / 4)
            for i, t in ipairs({
                { "t_day", colors.yellow, colors.black, "time_day" },
                { "t_noon", colors.orange, colors.black, "time_noon" },
                { "t_night", colors.blue, colors.white, "time_night" },
                { "t_mid", colors.purple, colors.white, "time_mid" }
            }) do
                ui.btn(2 + (i - 1) * (tw4 + 1), 5, ui.center(ctx.tr(t[1]), tw4), t[2], t[3], "world_cmd", t[4])
            end

            b.setCursorPos(1, 7) b.setTextColor(colors.lightBlue) b.write(ctx.tr("w_weather"))
            local tw3 = math.floor((w - 4) / 3)
            for i, wt in ipairs({
                { "wt_clear", colors.lime, colors.black, "weather_clear" },
                { "wt_rain", colors.lightBlue, colors.black, "weather_rain" },
                { "wt_thun", colors.purple, colors.white, "weather_thun" }
            }) do
                ui.btn(2 + (i - 1) * (tw3 + 1), 8, ui.center(ctx.tr(wt[1]), tw3), wt[2], wt[3], "world_cmd", wt[4])
            end

            b.setCursorPos(1, 10) b.setTextColor(colors.red) b.write(ctx.tr("w_diff"))
            local bw = math.floor((w - 3) / 2)
            ui.btn(2,      11, ui.center(ctx.tr("df_peaceful"), bw), colors.lime,   colors.black, "world_cmd", "diff_peace")
            ui.btn(3 + bw, 11, ui.center(ctx.tr("df_easy"),     bw), colors.green,  colors.white, "world_cmd", "diff_easy")
            ui.btn(2,      13, ui.center(ctx.tr("df_normal"),   bw), colors.orange, colors.black, "world_cmd", "diff_norm")
            ui.btn(3 + bw, 13, ui.center(ctx.tr("df_hard"),     bw), colors.red,    colors.white, "world_cmd", "diff_hard")

            local fb = {}
            ui.pushWrapped(fb, "", st.status.msg or "", st.status.ok and colors.lime or colors.red, w - 2)
            for i = 1, math.min(2, #fb) do b.setCursorPos(2, h - 3 + i) b.setTextColor(fb[i].color) b.write(ui.clip(fb[i].text, w - 2)) end
        end
        ui.footerBar(colors.gray)
        ui.btn(1, h, " " .. ctx.tr("home") .. " ", colors.red, colors.white, "sys_go_home", nil)
    end,
    onClick = function(ctx, hb)
        if hb.kind == "world_cmd" then
            st.status = { ok = true, msg = ctx.tr("busy") }
            ctx.net.send({ type = "world_cmd", action = hb.val })
            return true
        end
        return false
    end
}
