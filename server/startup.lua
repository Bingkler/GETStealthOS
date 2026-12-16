-- ==========================================
-- Stealth OS 本地服务端 v11.1.0（地下 Command Computer · 零丢包双队列架构）
-- 核心升级：
--   1. 云端节点激活：必须拥有 node_host 标签的 Stealth OS 云端账号才可激活
--   2. 动态本地管理员：激活时指定本地管理员 MC ID 并通过游戏内 8 位验证码核验
--   3. 运行期每 30 分钟云端心跳复核（吊销节点或收回 node_host 标签自动停服）
--   4. 支持便携端本地节点探测 (probe -> probe_ack) 与两段式激活
--   5. 保留纯 ASCII \uXXXX tellraw 验证码 + 4 级兜底 + 0.1s 玩家监控全功能
-- 需贴 1 个 Ender Modem，且 MC 服务端开启 http.enabled = true
-- ==========================================

local C = {
    VERSION = "11.1.0",
    API_BASE = "https://api.stealthos.tech",
    PROTOCOL = "stealth_mon_v10",
    CFG_FILE = "server_cfg.dat",
    DEV_FILE = "stealth_devices.dat",
    SMS_Q_FILE = "stealth_sms_queue.dat",
    CMD_TIMEOUT = 2.5,
    OTP_TTL = 60,
    SESSION_TTL = 35,
    CLOUD_HB_INT = 1800,
    CLOUD_RETRY_INT = 300,
    DESKTOP_INT = 1.5,
    LIST_INT = 1.0,
    WORLD_INT = 1.0,
    RULES_INT = 1.5,
    DP_INT = 2.0,
    DETAIL_INT = 0.1,
    HEAVY_MULT = 3,
    ACTION_HOLD = 2.0,
    APP_KEYS = { "player", "world", "rules", "datapack", "waypoints", "sms", "setting" },
    GAMERULES = {
        "keepInventory", "sendCommandFeedback", "commandBlockOutput",
        "doDaylightCycle", "doWeatherCycle", "mobGriefing",
        "doMobSpawning", "doFireTick", "doImmediateRespawn",
        "fallDamage", "doInsomnia", "showDeathMessages"
    }
}

if not commands then
    printError("Must run on a Command Computer!")
    return
end

math.randomseed(os.epoch("utc") + os.getComputerID())
local unpackFn = table.unpack or unpack

local S = {
    cfg = nil, -- { apiBase, nodeId, nodeSecret, serverName, adminMcId, cloudUser }
    devices = {},
    smsQueue = {},
    cmdQueue = {},
    rxCount = 0,
    sessions = {},
    otps = {},
    targetCache = {},
    lastPoll = { desktop = 0, list = 0, world = 0, rules = 0, datapack = 0, devices = 0 },
    reloadUntil = 0,
    sentCount = 0,
    lastOtpLog = "None",
    cloudStatus = "OK",
    revokedReason = nil,
    lastErr = nil
}

-- ================= [纯 ASCII \uXXXX 聊天转义词库（专供 tellraw）] =================

local L_JSON = {
    en = {
        chat_srv_init = "Local Admin Verify Code: ",
        chat_reg = "Local Bind Code: ",
        chat_pin = "PIN Change Code: ",
        chat_owner = "Owner Change Code: ",
        chat_new_owner = "New Owner Code: ",
        chat_valid = " (Valid 60s)",
        notify_1 = "Dev #%d (Owner: %s) ",
        notify_2 = "verified & requests local access! Open Master Pocket -> DEVICES.",
    },
    zh_cn = {
        chat_srv_init = "\\u672c\\u5730\\u7ba1\\u7406\\u5458\\u6838\\u9a8c\\u7801\\uff1a",
        chat_reg = "\\u8bbe\\u5907\\u672c\\u5730\\u7ed1\\u5b9a\\u9a8c\\u8bc1\\u7801\\uff1a",
        chat_pin = "\\u4fee\\u6539\\u5bc6\\u7801\\u9a8c\\u8bc1\\u7801\\uff1a",
        chat_owner = "\\u66f4\\u6539\\u6240\\u6709\\u8005\\u9a8c\\u8bc1\\u7801\\uff1a",
        chat_new_owner = "\\u65b0\\u6240\\u6709\\u8005\\u786e\\u8ba4\\u7801\\uff1a",
        chat_valid = "\\uff0860\\u79d2\\u5185\\u6709\\u6548\\uff09",
        notify_1 = "\\u8bbe\\u5907 #%d\\uff08\\u6240\\u6709\\u8005\\uff1a%s\\uff09",
        notify_2 = "\\u5df2\\u6838\\u9a8c\\u8eab\\u4efd\\u5e76\\u7533\\u8bf7\\u672c\\u5730\\u6743\\u9650\\uff01\\u8bf7\\u6253\\u5f00\\u4e3b\\u63a7\\u7aef -> \\u8bbe\\u5907\\u7ba1\\u7406 \\u5ba1\\u6279\\u3002",
    },
    zh_hk = {
        chat_srv_init = "\\u672c\\u6a5f\\u7ba1\\u7406\\u54e1\\u6838\\u5be6\\u78bc\\uff1a",
        chat_reg = "\\u88dd\\u7f6e\\u672c\\u6a5f\\u7d81\\u5b9a\\u9a57\\u8b49\\u78bc\\uff1a",
        chat_pin = "\\u66f4\\u6539\\u5bc6\\u78bc\\u9a57\\u8b49\\u78bc\\uff1a",
        chat_owner = "\\u66f4\\u6539\\u64c1\\u6709\\u8005\\u9a57\\u8b49\\u78bc\\uff1a",
        chat_new_owner = "\\u65b0\\u64c1\\u6709\\u8005\\u78ba\\u8a8d\\u78bc\\uff1a",
        chat_valid = "\\uff0860\\u79d2\\u5167\\u6709\\u6548\\uff09",
        notify_1 = "\\u88dd\\u7f6e #%d\\uff08\\u64c1\\u6709\\u8005\\uff1a%s\\uff09",
        notify_2 = "\\u5df2\\u6838\\u5be6\\u8eab\\u4efd\\u4e26\\u7533\\u8acb\\u672c\\u6a5f\\u6b0a\\u9650\\uff01\\u8acb\\u6253\\u958b\\u4e3b\\u63a7\\u7aef -> \\u88dd\\u7f6e\\u7ba1\\u7406 \\u5be9\\u6279\\u3002",
    },
}

-- ================= [服务端三语词库 (en / zh_cn / zh_hk)] =================

local L = {
    en = {
        err_name = "Invalid ID (A-Z,0-9,_)",
        err_offline = "%s is OFFLINE!",
        err_send_fail = "Chat send failed! Check server",
        otp_sent = "8-digit code sent to %s",
        err_no_otp = "No active code! Resend",
        err_expired = "Code expired! Resend",
        err_wrong_otp = "Wrong 8-digit code!",
        ok_master = "Local Admin verified!",
        ok_pending = "Verified! Wait for %s",
        ok_verified = "Code verified!",
        err_master = "Local Admin only!",
        err_notfound = "Device not found",
        ok_approved = "Approved Dev #%d",
        err_self_rev = "Cannot revoke self!",
        ok_revoked = "Revoked Dev #%d",
        err_self_del = "Cannot delete self!",
        ok_deleted = "Deleted Dev #%d",
        err_disabled = "App disabled by Admin",
        reloading = "Reloading... wait 5s",
        err_invalid = "Invalid request",
        err_perm = "Denied (Need OP Lv3+)",
        err_cmd = "Command failed!",
        ok_tp_to = "Teleported to %s",
        ok_kill = "Killed %s",
        ok_heal = "Healed %s",
        ok_gm_s = "%s -> Survival",
        ok_gm_c = "%s -> Creative",
        ok_gm_sp = "%s -> Spectator",
        ok_clr_eff = "Cleared effects: %s",
        ok_glow = "Glowing 60s: %s",
        ok_op = "Opped %s",
        ok_deop = "Deopped %s",
        ok_kick = "Kicked %s",
        ok_ban = "Banned %s",
        ok_time_day = "Time -> Day",
        ok_time_noon = "Time -> Noon",
        ok_time_night = "Time -> Night",
        ok_time_mid = "Time -> Midnight",
        ok_weather_clear = "Weather -> Clear",
        ok_weather_rain = "Weather -> Rain",
        ok_weather_thun = "Weather -> Thunder",
        ok_diff_peace = "Difficulty -> Peaceful",
        ok_diff_easy = "Difficulty -> Easy",
        ok_diff_norm = "Difficulty -> Normal",
        ok_diff_hard = "Difficulty -> Hard",
        ok_dp_en = "Enabled: %s",
        ok_dp_dis = "Disabled: %s",
        err_dp = "Datapack op failed!",
        ok_wp_tp = "Teleported to %s",
        err_wp_offline = "You are offline!",
        err_sms_target = "Target #%d not bound/active",
        err_sms_perm = "Target #%d has SMS disabled"
    },
    zh_cn = {
        err_name = "名称无效(仅字母数字下划线)",
        err_offline = "玩家 %s 当前离线！",
        err_send_fail = "验证码发送失败，请检查服务端",
        otp_sent = "8位验证码已发给 %s",
        err_no_otp = "无有效验证码，请重发",
        err_expired = "验证码已过期，请重发",
        err_wrong_otp = "8位验证码错误！",
        ok_master = "本地管理员核验通过！",
        ok_pending = "身份已核验，等待 %s 审批",
        ok_verified = "验证通过！",
        err_master = "仅本地管理员可操作！",
        err_notfound = "未找到该设备",
        ok_approved = "已批准设备 #%d",
        err_self_rev = "不能停用当前主控端！",
        ok_revoked = "已停用设备 #%d",
        err_self_del = "不能删除当前主控端！",
        ok_deleted = "已删除设备 #%d",
        err_disabled = "该应用已被管理员禁用",
        reloading = "正在重载，请等待5秒",
        err_invalid = "无效请求",
        err_perm = "权限不足(需3级OP)",
        err_cmd = "指令执行失败！",
        ok_tp_to = "已传送至 %s",
        ok_kill = "已击杀 %s",
        ok_heal = "已治愈 %s",
        ok_gm_s = "%s -> 生存模式",
        ok_gm_c = "%s -> 创造模式",
        ok_gm_sp = "%s -> 旁观模式",
        ok_clr_eff = "已清空效果：%s",
        ok_glow = "已发光60秒：%s",
        ok_op = "已给予OP：%s",
        ok_deop = "已撤销OP：%s",
        ok_kick = "已踢出：%s",
        ok_ban = "已封禁：%s",
        ok_time_day = "时间已设为：白天",
        ok_time_noon = "时间已设为：正午",
        ok_time_night = "时间已设为：夜晚",
        ok_time_mid = "时间已设为：午夜",
        ok_weather_clear = "天气已设为：晴天",
        ok_weather_rain = "天气已设为：下雨",
        ok_weather_thun = "天气已设为：雷暴",
        ok_diff_peace = "难度已设为：和平",
        ok_diff_easy = "难度已设为：简单",
        ok_diff_norm = "难度已设为：普通",
        ok_diff_hard = "难度已设为：困难",
        ok_dp_en = "已启用：%s",
        ok_dp_dis = "已停用：%s",
        err_dp = "数据包操作失败！",
        ok_wp_tp = "已传送至：%s",
        err_wp_offline = "你当前未在线！",
        err_sms_target = "终端 #%d 未绑定或未启用",
        err_sms_perm = "终端 #%d 未开通短信权限"
    },
    zh_hk = {
        err_name = "名稱無效(僅英數底線)",
        err_offline = "玩家 %s 現正離線！",
        err_send_fail = "驗證碼發送失敗，請檢查伺服器",
        otp_sent = "8位驗證碼已發給 %s",
        err_no_otp = "沒有有效驗證碼，請重發",
        err_expired = "驗證碼已逾時，請重發",
        err_wrong_otp = "8位驗證碼錯誤！",
        ok_master = "本機管理員核實成功！",
        ok_pending = "身份已核實，等待 %s 審批",
        ok_verified = "驗證成功！",
        err_master = "僅限本機管理員操作！",
        err_notfound = "找不到該裝置",
        ok_approved = "已批准裝置 #%d",
        err_self_rev = "無法停用目前主控端！",
        ok_revoked = "已停用裝置 #%d",
        err_self_del = "無法刪除目前主控端！",
        ok_deleted = "已刪除裝置 #%d",
        err_disabled = "此應用程式已被停用",
        reloading = "正在重載，請稍候5秒",
        err_invalid = "無效請求",
        err_perm = "權限不足(需3級OP)",
        err_cmd = "指令執行失敗！",
        ok_tp_to = "已傳送至 %s",
        ok_kill = "已擊殺 %s",
        ok_heal = "已治癒 %s",
        ok_gm_s = "%s -> 生存模式",
        ok_gm_c = "%s -> 創造模式",
        ok_gm_sp = "%s -> 旁觀模式",
        ok_clr_eff = "已清除效果：%s",
        ok_glow = "已發光60秒：%s",
        ok_op = "已給予OP：%s",
        ok_deop = "已撤銷OP：%s",
        ok_kick = "已踢出：%s",
        ok_ban = "已封禁：%s",
        ok_time_day = "時間已設為：日間",
        ok_time_noon = "時間已設為：正午",
        ok_time_night = "時間已設為：夜晚",
        ok_time_mid = "時間已設為：午夜",
        ok_weather_clear = "天氣已設為：晴朗",
        ok_weather_rain = "天氣已設為：落雨",
        ok_weather_thun = "天氣已設為：雷暴",
        ok_diff_peace = "難度已設為：和平",
        ok_diff_easy = "難度已設為：簡單",
        ok_diff_norm = "難度已設為：普通",
        ok_diff_hard = "難度已設為：困難",
        ok_dp_en = "已啟用：%s",
        ok_dp_dis = "已停用：%s",
        err_dp = "數據包操作失敗！",
        ok_wp_tp = "已傳送至：%s",
        err_wp_offline = "你目前未在線！",
        err_sms_target = "終端 #%d 未綁定或未啟用",
        err_sms_perm = "終端 #%d 未開通訊息權限"
    }
}

local U, P, CMD, CLOUD, NET = {}, {}, {}, {}, {}

-- ================= [基础工具与持久化] =================

function U.now() return os.epoch("utc") / 1000 end

function U.adminName()
    return (S.cfg and S.cfg.adminMcId) or "Admin"
end

function U.normLang(lang)
    if lang == "en" or lang == "zh_cn" or lang == "zh_hk" then return lang end
    return "zh_cn"
end

function U.devLang(sid, reqLang)
    if reqLang == "en" or reqLang == "zh_cn" or reqLang == "zh_hk" then return reqLang end
    local d = S.devices[sid]
    if d and d.lang then return U.normLang(d.lang) end
    return "zh_cn"
end

function U.masterLang()
    for _, d in pairs(S.devices) do
        if d.isMaster and d.status == "active" and d.lang then
            return U.normLang(d.lang)
        end
    end
    return "zh_cn"
end

function U.tr(lang, key, ...)
    local tbl = L[U.normLang(lang)] or L.zh_cn
    local s = tbl[key] or L.en[key] or key
    if select("#", ...) > 0 then return string.format(s, ...) end
    return s
end

function U.trJson(lang, key, ...)
    local tbl = L_JSON[U.normLang(lang)] or L_JSON.zh_cn
    local s = tbl[key] or L_JSON.en[key] or key
    if select("#", ...) > 0 then return string.format(s, ...) end
    return s
end

function U.isMasterName(name)
    return type(name) == "string" and string.lower(name) == string.lower(U.adminName())
end

function U.validPlayerName(name)
    return type(name) == "string" and #name >= 1 and #name <= 16 and name:match("^[%w_]+$") ~= nil
end

function U.genOtp8()
    local t = {}
    for i = 1, 8 do t[i] = tostring(math.random(0, 9)) end
    return table.concat(t)
end

function U.defaultApps(allOn)
    if allOn then
        return { player = true, world = true, rules = true, datapack = true, waypoints = true, sms = true, setting = true }
    end
    return { player = true, world = false, rules = false, datapack = false, waypoints = false, sms = false, setting = true }
end

function U.saveCfg()
    local f = fs.open(C.CFG_FILE, "w")
    if f then f.write(textutils.serialize(S.cfg)) f.close() end
end

function U.loadCfg()
    if fs.exists(C.CFG_FILE) then
        local f = fs.open(C.CFG_FILE, "r")
        if f then
            local raw = f.readAll() f.close()
            local ok, t = pcall(textutils.unserialize, raw)
            if ok and type(t) == "table" and t.nodeId and t.nodeSecret and t.adminMcId then
                S.cfg = t
                return true
            end
        end
    end
    return false
end

function U.saveDevices()
    local f = fs.open(C.DEV_FILE, "w")
    if f then f.write(textutils.serialize(S.devices)) f.close() end
end

function U.loadDevices()
U.loadSmsQueue()
    if fs.exists(C.DEV_FILE) then
        local f = fs.open(C.DEV_FILE, "r")
        if f then
            local raw = f.readAll() f.close()
            local ok, tbl = pcall(textutils.unserialize, raw)
            if ok and type(tbl) == "table" then
                S.devices = tbl
                -- 兼容旧版存档升级：自动为主控管理员补齐新增的本地应用权限 (waypoints)
                for _, d in pairs(S.devices) do
                    if type(d) == "table" and d.isMaster then
                        d.apps = d.apps or U.defaultApps(true)
                        if d.apps.waypoints == nil then d.apps.waypoints = true end
                        if d.apps.sms == nil then d.apps.sms = true end
                    end
                end
            end
        end
    end
end


function U.saveSmsQueue()
    local f = fs.open(C.SMS_Q_FILE, "w")
    if f then f.write(textutils.serialize(S.smsQueue)) f.close() end
end

function U.loadSmsQueue()
    if fs.exists(C.SMS_Q_FILE) then
        local f = fs.open(C.SMS_Q_FILE, "r")
        if f then
            local raw = f.readAll() f.close()
            local ok, tbl = pcall(textutils.unserialize, raw)
            if ok and type(tbl) == "table" then S.smsQueue = tbl end
        end
    end
end

-- 将任意 UTF-8 文本安全转义为纯 ASCII \uXXXX JSON 字符串（不依赖 #str，支持按字符数安全截断）
function U.jsonEscapeAscii(str, maxChars)
    str = tostring(str or "")
    local out = {}
    local i, chars = 1, 0
    while true do
        local b = str:byte(i)
        if not b then break end
        if maxChars and chars >= maxChars then break end
        if b < 0 then b = b + 256 end
        if b > 255 then
            if b <= 0xFFFF then
                table.insert(out, string.format("\\u%04x", b))
            else
                local u = b - 0x10000
                table.insert(out, string.format("\\u%04x\\u%04x", 0xD800 + math.floor(u / 1024), 0xDC00 + (u % 1024)))
            end
            i = i + 1
            chars = chars + 1
        elseif b < 128 then
            if b == 92 then table.insert(out, "\\\\")
            elseif b == 34 then table.insert(out, '\\"')
            elseif b == 10 or b == 13 then table.insert(out, " ")
            elseif b >= 32 then table.insert(out, string.char(b)) end
            i = i + 1
            chars = chars + 1
        else
            local cp, step = nil, 1
            if b >= 240 then
                local b2, b3, b4 = str:byte(i + 1), str:byte(i + 2), str:byte(i + 3)
                if b2 and b3 and b4 then
                    if b2 < 0 then b2 = b2 + 256 end
                    if b3 < 0 then b3 = b3 + 256 end
                    if b4 < 0 then b4 = b4 + 256 end
                    if b2 >= 128 and b2 < 192 and b3 >= 128 and b3 < 192 and b4 >= 128 and b4 < 192 then
                        cp = ((b % 8) * 262144) + ((b2 % 64) * 4096) + ((b3 % 64) * 64) + (b4 % 64)
                        step = 4
                    end
                end
            elseif b >= 224 then
                local b2, b3 = str:byte(i + 1), str:byte(i + 2)
                if b2 and b3 then
                    if b2 < 0 then b2 = b2 + 256 end
                    if b3 < 0 then b3 = b3 + 256 end
                    if b2 >= 128 and b2 < 192 and b3 >= 128 and b3 < 192 then
                        cp = ((b % 16) * 4096) + ((b2 % 64) * 64) + (b3 % 64)
                        step = 3
                    end
                end
            elseif b >= 192 then
                local b2 = str:byte(i + 1)
                if b2 then
                    if b2 < 0 then b2 = b2 + 256 end
                    if b2 >= 128 and b2 < 192 then
                        cp = ((b % 32) * 64) + (b2 % 64)
                        step = 2
                    end
                end
            end
            if not cp then cp = b step = 1 end
            if cp <= 0xFFFF then
                table.insert(out, string.format("\\u%04x", cp))
            else
                local u = cp - 0x10000
                table.insert(out, string.format("\\u%04x\\u%04x", 0xD800 + math.floor(u / 1024), 0xDC00 + (u % 1024)))
            end
            i = i + step
            chars = chars + 1
        end
    end
    return table.concat(out)
end

function U.countPending()
    local n = 0
    for _, d in pairs(S.devices) do if d.status == "pending" then n = n + 1 end end
    return n
end

function U.buildDeviceList()
    local list = {}
    for id, d in pairs(S.devices) do
        table.insert(list, {
            id = tonumber(id) or id,
            owner = d.owner or "?",
            status = d.status or "pending",
            isMaster = (d.isMaster == true),
            apps = d.apps or U.defaultApps(false)
        })
    end
    local prio = { pending = 1, active = 2, rejected = 3 }
    table.sort(list, function(a, b)
        local pa, pb = prio[a.status] or 9, prio[b.status] or 9
        if pa ~= pb then return pa < pb end
        return (tonumber(a.id) or 0) < (tonumber(b.id) or 0)
    end)
    return list
end

function U.ensureModemOpen()
    local m = peripheral.find("modem", function(_, dev) return dev.isWireless() end)
    if m then
        local name = peripheral.getName(m)
        if not rednet.isOpen(name) then pcall(rednet.open, name) end
        return true
    end
    return false
end

-- ================= [云端 HTTP 通信] =================

function CLOUD.postJson(path, payload)
    if not http or not http.post then
        return false, 0, { error = "HTTP disabled on Minecraft server!" }
    end
    local base = (S.cfg and S.cfg.apiBase) or C.API_BASE
    local url = base:gsub("/+$", "") .. path
    local body = textutils.serializeJSON(payload or {})
    local ok, resp, err = pcall(http.post, url, body, { ["Content-Type"] = "application/json" })
    if not ok then
        return false, 0, { error = tostring(resp) }
    end
    if not resp then
        return false, 0, { error = tostring(err or "Connection failed") }
    end
    local code = resp.getResponseCode and resp.getResponseCode() or 200
    local raw = resp.readAll() or ""
    resp.close()
    local jok, data = pcall(textutils.unserializeJSON, raw)
    if not jok or type(data) ~= "table" then
        data = { ok = false, error = "HTTP " .. tostring(code) }
    end
    return (code >= 200 and code < 300 and data.ok == true), code, data
end

function CLOUD.heartbeat()
    if not S.cfg then return false, "No config" end
    local ok, code, data = CLOUD.postJson("/node/heartbeat", {
        node_id = S.cfg.nodeId,
        node_secret = S.cfg.nodeSecret
    })
    if code == 0 or code >= 500 then
        S.cloudStatus = "RETRY (" .. tostring(code) .. ")"
        return true, nil -- 瞬时网络抖动不断服
    end
    if not ok or data.active == false then
        local reason = (data and (data.reason or data.error)) or ("HTTP " .. tostring(code))
        S.cloudStatus = "REVOKED"
        S.revokedReason = reason
        return false, reason
    end
    local changed = false
    if data.server_name and data.server_name ~= "" and data.server_name ~= S.cfg.serverName then
        S.cfg.serverName = data.server_name
        changed = true
    end
    if data.admin_mc_id and data.admin_mc_id ~= "" and data.admin_mc_id ~= S.cfg.adminMcId then
        S.cfg.adminMcId = data.admin_mc_id
        changed = true
    end
    if changed then U.saveCfg() end
    S.cloudStatus = "OK"
    return true, nil
end

-- ================= [带超时保护的指令执行] =================

function CMD.execRaw(cmd, timeout)
    local ok, res, done = false, nil, false
    local t = os.startTimer(timeout or C.CMD_TIMEOUT)
    parallel.waitForAny(
        function()
            ok, res = commands.exec(cmd)
            done = true
        end,
        function()
            while true do
                local _, id = os.pullEvent("timer")
                if id == t then return end
            end
        end
    )
    if done then os.cancelTimer(t) end
    if not done or not ok then return false, (type(res) == "table" and res or nil) end
    return true, (type(res) == "table" and res or {})
end

function CMD.exec(cmd, timeout)
    local ok, res = CMD.execRaw(cmd, timeout)
    if not ok then
        local errTxt = (type(res) == "table" and res[1]) or ""
        return false, errTxt
    end
    return true, res[1] or ""
end

function CMD.execAll(cmd, timeout)
    local ok, res = CMD.execRaw(cmd, timeout)
    if not ok then return false, "" end
    return true, table.concat(res, " ")
end

function CMD.initScoreboards()
    parallel.waitForAll(
        function() CMD.exec("scoreboard objectives add cc_atk minecraft.custom:minecraft.damage_dealt") end,
        function() CMD.exec("scoreboard objectives add cc_drop minecraft.custom:minecraft.drop") end,
        function() CMD.exec("scoreboard objectives add cc_chest minecraft.custom:minecraft.open_chest") end,
        function() CMD.exec("scoreboard objectives add cc_craft minecraft.custom:minecraft.interact_with_crafting_table") end,
        function() CMD.exec("scoreboard objectives add cc_trade minecraft.custom:minecraft.traded_with_villager") end
    )
end

function CMD.fetchOnlinePlayers()
    local ok, line = CMD.exec("list")
    local list = {}
    if not ok or not line then return list end
    local after = line:match(":%s*(.+)$")
    if after then
        for name in after:gmatch("[^,]+") do
            local cl = name:match("^%s*(.-)%s*$")
            if cl ~= "" then table.insert(list, cl) end
        end
    end
    table.sort(list, function(a, b) return string.lower(a) < string.lower(b) end)
    return list
end

function CMD.resolveOnlinePlayer(playerName)
    local lowTarget = string.lower(tostring(playerName or ""))
    local online = CMD.fetchOnlinePlayers()
    for _, nm in ipairs(online) do
        if string.lower(nm) == lowTarget then return nm end
    end
    return nil
end

function CMD.sendOtpChat(playerName, code, labelKey, lang)
    if not U.validPlayerName(playerName) then return false, playerName, false end

    local exact = CMD.resolveOnlinePlayer(playerName)
    local target = exact or playerName
    local sel = string.format('@a[name="%s",limit=1]', target)

    if not exact then
        if not CMD.exec("execute if entity " .. sel) then
            S.lastOtpLog = "OFFLINE: " .. target
            return false, target, true
        end
    end

    local lbl = U.trJson(lang, labelKey)
    local valTxt = U.trJson(lang, "chat_valid")
    local json = string.format(
        '[{"text":"[StealthOS] ","color":"aqua","bold":true},{"text":"%s","color":"white"},{"text":"%s","color":"yellow","bold":true},{"text":"%s","color":"gray"}]',
        lbl, code, valTxt
    )

    local ok, err = CMD.exec("tellraw " .. sel .. " " .. json)
    if not ok then ok, err = CMD.exec("tellraw " .. target .. " " .. json) end
    if not ok then
        local asciiJson = string.format(
            '[{"text":"[StealthOS] ","color":"aqua","bold":true},{"text":"Code: ","color":"white"},{"text":"%s","color":"yellow","bold":true},{"text":" (60s)","color":"gray"}]',
            code
        )
        ok, err = CMD.exec("tellraw " .. sel .. " " .. asciiJson)
    end
    if not ok then
        ok, err = CMD.exec(string.format("msg %s [StealthOS] Code: %s (60s)", target, code))
    end

    S.lastOtpLog = ok and ("OK -> " .. target) or ("FAIL -> " .. target .. " (" .. tostring(err or ""):sub(1, 16) .. ")")
    return ok, target, false
end

function CMD.notifyMasterPending(devId, ownerName)
    local admin = U.adminName()
    local sel = string.format('@a[name="%s",limit=1]', admin)
    local ml = U.masterLang()
    local p1 = U.trJson(ml, "notify_1", tonumber(devId) or 0, ownerName)
    local p2 = U.trJson(ml, "notify_2")
    local json = string.format(
        '[{"text":"[StealthOS] ","color":"gold","bold":true},{"text":"%s","color":"yellow"},{"text":"%s","color":"white"}]',
        p1, p2
    )
    local ok = CMD.exec("tellraw " .. sel .. " " .. json)
    if not ok then
        pcall(CMD.exec, string.format('tellraw %s "[StealthOS] Dev #%d (%s) requests local access."', sel, tonumber(devId) or 0, ownerName))
    end
end

-- ================= [首次开机：云端节点激活向导] =================

local function runActivationWizard()
    while true do
        term.setBackgroundColor(colors.black)
        term.clear()
        term.setCursorPos(1, 1)
        term.setTextColor(colors.cyan)
        print("====================================")
        print("  Stealth OS Local Node Setup v10")
        print("====================================")
        term.setTextColor(colors.lightGray)
        print("Requires a Stealth OS Cloud account")
        print("with [node_host] tag (stealthos.tech)")

        local online = CMD.fetchOnlinePlayers()
        if #online > 0 then
            term.setTextColor(colors.lime)
            print("Online: " .. table.concat(online, ", "):sub(1, 38))
        end
        print("")

        if not http then
            term.setTextColor(colors.red)
            print("ERROR: HTTP is disabled in CC config!")
            return false
        end

        term.setTextColor(colors.yellow) write("Cloud Account (user/email): ")
        term.setTextColor(colors.white)  local account = read()
        account = tostring(account or ""):match("^%s*(.-)%s*$")

        term.setTextColor(colors.yellow) write("Cloud Password: ")
        term.setTextColor(colors.white)  local password = read("*")

        term.setTextColor(colors.yellow) write("Server Name (e.g. MySMP): ")
        term.setTextColor(colors.white)  local serverName = read()
        serverName = tostring(serverName or ""):match("^%s*(.-)%s*$")
        if serverName == "" then serverName = "StealthSMP" end

        term.setTextColor(colors.yellow) write("Local Admin MC ID: ")
        term.setTextColor(colors.white)  local adminMcId = read()
        adminMcId = tostring(adminMcId or ""):match("^%s*(.-)%s*$")

        if not U.validPlayerName(adminMcId) then
            term.setTextColor(colors.red)
            print("\nInvalid MC ID! Press any key to retry.")
            os.pullEvent("key")
        else
            term.setTextColor(colors.cyan)
            print("\n[1/2] Sending 8-digit code to " .. adminMcId .. "...")
            local code = U.genOtp8()
            local sent, exactName, isOffline = CMD.sendOtpChat(adminMcId, code, "chat_srv_init", "zh_cn")
            if not sent then
                term.setTextColor(colors.red)
                print(isOffline and ("Player " .. exactName .. " is OFFLINE!") or "Failed to send chat OTP!")
                print("Make sure the Local Admin is online.")
                print("Press any key to retry...")
                os.pullEvent("key")
            else
                local verified = false
                local expires = U.now() + 60
                term.setTextColor(colors.lime)
                print("Code sent to " .. exactName .. " chat! (Valid 60s)")
                while true do
                    term.setTextColor(colors.yellow)
                    write("Enter 8-digit code (or 'r' resend): ")
                    term.setTextColor(colors.white)
                    local inp = tostring(read() or ""):match("^%s*(.-)%s*$")
                    if inp == "r" or inp == "R" then
                        code = U.genOtp8()
                        local ok2 = CMD.sendOtpChat(exactName, code, "chat_srv_init", "zh_cn")
                        expires = U.now() + 60
                        term.setTextColor(ok2 and colors.lime or colors.red)
                        print(ok2 and "Resent new 8-digit code!" or "Resend failed!")
                    elseif U.now() > expires then
                        term.setTextColor(colors.red)
                        print("Code expired! Type 'r' to resend.")
                    elseif inp == code then
                        verified = true
                        break
                    else
                        term.setTextColor(colors.red)
                        print("Wrong code! Try again.")
                    end
                end

                if verified then
                    term.setTextColor(colors.cyan)
                    print("\n[2/2] Activating node on api.stealthos.tech...")
                    local ok, statusCode, data = CLOUD.postJson("/node/activate", {
                        account = account,
                        password = password,
                        server_name = serverName,
                        admin_mc_id = exactName,
                        computer_id = os.getComputerID()
                    })
                    if ok and data.node_id and data.node_secret then
                        S.cfg = {
                            apiBase = C.API_BASE,
                            nodeId = data.node_id,
                            nodeSecret = data.node_secret,
                            serverName = data.server_name or serverName,
                            adminMcId = data.admin_mc_id or exactName,
                            cloudUser = data.owner_username or account
                        }
                        U.saveCfg()
                        term.setTextColor(colors.lime)
                        print("\nNode Activated Successfully!")
                        print("Node ID : " .. S.cfg.nodeId)
                        print("Server  : " .. S.cfg.serverName)
                        print("Admin   : " .. S.cfg.adminMcId)
                        sleep(2)
                        return true
                    else
                        term.setTextColor(colors.red)
                        print("\nActivation Denied (HTTP " .. tostring(statusCode) .. "):")
                        print(tostring(data and data.error or "Unknown error"))
                        if data and data.code == "MISSING_TAG" then
                            term.setTextColor(colors.yellow)
                            print("\nApply for [node_host] at:")
                            print("https://stealthos.tech")
                        end
                        term.setTextColor(colors.lightGray)
                        print("\nPress any key to retry...")
                        os.pullEvent("key")
                    end
                end
            end
        end
    end
end

-- ================= [NBT 与数据解析器] =================

function P.num(line)
    if not line then return nil end
    local tok = line:match("([%-%+%d%.eE]+)[bBsSlLfFdD]?%s*$")
    return tonumber(tok)
end

function P.score(ok, line)
    if not ok or not line then return 0 end
    local val = line:match("(%-?%d+)%s*%[") or line:match("has%s+(%-?%d+)")
    return tonumber(val) or 0
end

function P.pos(line)
    if not line then return nil end
    local inside = line:match("%[([^%]]+)%]")
    if not inside then return nil end
    local coords = {}
    for part in inside:gmatch("[^,]+") do
        local clean = part:gsub("[bBsSlLfFdD%s]", "")
        table.insert(coords, tonumber(clean) or 0)
    end
    return (#coords >= 3) and { coords[1], coords[2], coords[3] } or nil
end

function P.gameMode(n)
    if n == 0 then return "survival", colors.lime
    elseif n == 1 then return "creative", colors.yellow
    elseif n == 2 then return "adventure", colors.magenta
    elseif n == 3 then return "spectator", colors.lightBlue
    else return "unknown", colors.lightGray end
end

function P.dim(raw)
    if not raw or raw == "" then return "unknown", "Unknown", colors.lightGray end
    if raw == "minecraft:overworld" then return "overworld", "Overworld", colors.lime
    elseif raw == "minecraft:the_nether" then return "nether", "Nether", colors.red
    elseif raw == "minecraft:the_end" then return "end", "The End", colors.magenta
    else
        local s = raw:gsub("^[^:]+:", "")
        s = s:gsub("_", " ")
        s = s:gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b end)
        return "custom", s, colors.cyan
    end
end

function P.idName(id)
    local s = tostring(id or ""):match(":(.+)$") or tostring(id or "")
    s = s:gsub("_", " ")
    s = s:gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b end)
    return s
end

function P.isBackpack(id)
    if type(id) ~= "string" then return false end
    local lid = string.lower(id)
    if not lid:find("^travelersbackpack:") then return false end
    local path = lid:match("^travelersbackpack:(.+)$") or ""
    if path == "" or path:find("upgrade") or path:find("hose") or path:find("tank")
       or path:find("sleeping_bag") or path:find("nozzle") then return false end
    return true
end

function P.itemName(id)
    local base = P.idName(id)
    if P.isBackpack(id) and not string.lower(base):find("backpack") then return base .. " Backpack" end
    return base
end

function P.roman(n)
    local m = { "I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX", "X" }
    return m[n] or tostring(n)
end

function P.duration(ticks)
    if ticks < 0 then return "INF" end
    local s = math.floor(ticks / 20)
    return string.format("%02d:%02d", math.floor(s / 60), s % 60)
end

function P.splitCompounds(line)
    local blocks = {}
    if not line then return blocks end
    local sIdx = line:find("%[")
    local eIdx = line:match(".*()%]")
    if not sIdx or not eIdx or eIdx <= sIdx then return blocks end
    local bd, kd = 0, 0
    local inStr, esc, bStart = false, false, nil
    for i = sIdx + 1, eIdx - 1 do
        local ch = line:sub(i, i)
        if inStr then
            if esc then esc = false elseif ch == "\\" then esc = true elseif ch == '"' then inStr = false end
        else
            if ch == '"' then inStr = true
            elseif ch == "[" then kd = kd + 1
            elseif ch == "]" then kd = math.max(0, kd - 1)
            elseif ch == "{" then if bd == 0 and kd == 0 then bStart = i end bd = bd + 1
            elseif ch == "}" then bd = bd - 1 if bd == 0 and kd == 0 and bStart then table.insert(blocks, line:sub(bStart, i)) bStart = nil end end
        end
    end
    return blocks
end

function P.stripNested(comp)
    local inner = comp:sub(2, -2)
    local out = {}
    local bd, kd = 0, 0
    local inStr, esc = false, false
    for i = 1, #inner do
        local ch = inner:sub(i, i)
        if inStr then
            if bd == 0 and kd == 0 then table.insert(out, ch) end
            if esc then esc = false elseif ch == "\\" then esc = true elseif ch == '"' then inStr = false end
        else
            if ch == '"' then inStr = true if bd == 0 and kd == 0 then table.insert(out, ch) end
            elseif ch == "{" then bd = bd + 1
            elseif ch == "}" then bd = math.max(0, bd - 1)
            elseif ch == "[" then kd = kd + 1
            elseif ch == "]" then kd = math.max(0, kd - 1)
            elseif bd == 0 and kd == 0 then table.insert(out, ch) end
        end
    end
    return table.concat(out)
end

function P.wornBackpack(lineAttach)
    if not lineAttach or not lineAttach:find("travelersbackpack:") then return nil end
    local stack, comps = {}, {}
    local inStr, esc = false, false
    for i = 1, #lineAttach do
        local ch = lineAttach:sub(i, i)
        if inStr then
            if esc then esc = false elseif ch == "\\" then esc = true elseif ch == '"' then inStr = false end
        else
            if ch == '"' then inStr = true
            elseif ch == "{" then table.insert(stack, { s = i, d = #stack + 1 })
            elseif ch == "}" then local top = table.remove(stack) if top then top.e = i table.insert(comps, top) end end
        end
    end
    local cands, from = {}, 1
    while true do
        local s, e, id = lineAttach:find('id:%s*"(travelersbackpack:[^"]+)"', from)
        if not s then break end
        from = e + 1
        if P.isBackpack(id) then
            local best = nil
            for _, c in ipairs(comps) do if c.s < s and c.e > e and (not best or c.d > best.d) then best = c end end
            if best then
                local raw = lineAttach:sub(best.s, best.e)
                table.insert(cands, { id = id, raw = raw, d = best.d, span = best.e - best.s, has = raw:find("travelersbackpack:") ~= nil })
            end
        end
    end
    if #cands == 0 then return nil end
    table.sort(cands, function(a, b)
        if a.d ~= b.d then return a.d < b.d end
        if a.has ~= b.has then return a.has end
        return a.span > b.span
    end)
    local ch = cands[1]
    return { slot = -999, id = ch.id, name = P.itemName(ch.id), shortStyle = P.idName(ch.id), count = 1, raw = ch.raw, isBackpack = true, worn = true }
end

function P.effects(line)
    local out = {}
    for _, blk in ipairs(P.splitCompounds(line)) do
        local flat = P.stripNested(blk)
        local id = flat:match('id:%s*"([^"]+)"')
        local amp = tonumber(flat:match("amplifier:%s*(%-?%d+)")) or 0
        if amp < 0 then amp = amp + 256 end
        local dur = tonumber(flat:match("duration:%s*(%-?%d+)")) or 0
        if id then table.insert(out, { id = id, name = P.idName(id), level = P.roman(amp + 1), time = P.duration(dur) }) end
    end
    return out
end

function P.inventory(line)
    local inv = { armor = {}, offhand = nil, hotbar = {}, bag = {}, bySlot = {}, usedSlots = 0, totalCount = 0 }
    for _, blk in ipairs(P.splitCompounds(line)) do
        local flat = P.stripNested(blk)
        local slot = tonumber(flat:match("Slot:%s*(%-?%d+)[bB]?"))
        local count = tonumber(flat:match("[Cc]ount:%s*(%d+)[bB]?")) or 1
        local id = flat:match('id:%s*"([^"]+)"')
        if slot and id then
            local isBp = P.isBackpack(id)
            local entry = { slot = slot, id = id, name = P.itemName(id), shortStyle = isBp and P.idName(id) or nil, count = count, raw = blk, isBackpack = isBp }
            inv.bySlot[slot] = entry
            inv.totalCount = inv.totalCount + count
            if slot >= 100 and slot <= 103 then inv.armor[slot] = entry
            elseif slot == -106 then inv.offhand = entry
            elseif slot >= 0 and slot <= 8 then table.insert(inv.hotbar, entry) inv.usedSlots = inv.usedSlots + 1
            elseif slot >= 9 and slot <= 35 then table.insert(inv.bag, entry) inv.usedSlots = inv.usedSlots + 1 end
        end
    end
    table.sort(inv.hotbar, function(a, b) return a.slot < b.slot end)
    table.sort(inv.bag, function(a, b) return a.slot < b.slot end)
    return inv
end

-- ================= [数据采集模块] =================

function CMD.fetchDesktopInfo()
    local players, okDt, lineDt = {}, false, ""
    parallel.waitForAll(
        function() players = CMD.fetchOnlinePlayers() end,
        function() okDt, lineDt = CMD.exec("time query daytime") end
    )
    return { type = "desktop", playerCount = #players, daytime = (okDt and P.num(lineDt)) or 0, pendingCount = U.countPending() }
end

function CMD.fetchWorldInfo()
    local okDt, lineDt, okDay, lineDay, okDiff, lineDiff
    parallel.waitForAll(
        function() okDt, lineDt = CMD.exec("time query daytime") end,
        function() okDay, lineDay = CMD.exec("time query day") end,
        function() okDiff, lineDiff = CMD.exec("difficulty") end
    )
    local diffRaw = (okDiff and lineDiff:match("is%s+([%a]+)")) or "?"
    return { type = "world", daytime = (okDt and P.num(lineDt)) or 0, day = (okDay and P.num(lineDay)) or 0, difficulty = string.lower(diffRaw) }
end

function CMD.fetchGamerules()
    local states, tasks = {}, {}
    for _, rule in ipairs(C.GAMERULES) do
        local r = rule
        table.insert(tasks, function()
            local ok, line = CMD.exec("gamerule " .. r)
            if ok and line then
                local low = string.lower(line)
                if low:match("true%s*$") then states[r] = true elseif low:match("false%s*$") then states[r] = false end
            end
        end)
    end
    parallel.waitForAll(unpackFn(tasks))
    return { type = "rules", rules = states }
end

function CMD.fetchDatapacks()
    local okEn, lineEn, okAv, lineAv
    parallel.waitForAll(
        function() okEn, lineEn = CMD.execAll("datapack list enabled") end,
        function() okAv, lineAv = CMD.execAll("datapack list available") end
    )
    local function parseIds(line)
        local ids = {}
        local after = line and line:match(":%s*(.+)$")
        if after then for id in after:gmatch("%[([^%]]+)%]") do local cl = id:match("^%s*(.-)%s*$") if cl ~= "" then table.insert(ids, cl) end end end
        return ids
    end
    local function classify(id)
        local low = string.lower(id)
        if low:find("^file/") then
            local n = id:gsub("^file/", "")
            n = n:gsub("%.zip$", "")
            return "file", n, 1
        elseif low == "vanilla" or low == "bundle" or low == "trade_rebalance" or low:find("^update_") then
            return "vanilla", id, 2
        elseif low:find("^mod/") or low:find("^mod:") or low:find(":") then
            local n = id:gsub("^mod/", "")
            n = n:gsub("^mod:", "")
            return "mod", n, 3
        end
        return "other", id, 2
    end
    local packs, seen = {}, {}
    local enIds = okEn and parseIds(lineEn) or {}
    local avIds = okAv and parseIds(lineAv) or {}
    for idx, id in ipairs(enIds) do if not seen[id] then seen[id] = true local src, name, prio = classify(id) table.insert(packs, { id = id, name = name, src = src, prio = prio, enabled = true, order = idx }) end end
    for _, id in ipairs(avIds) do if not seen[id] then seen[id] = true local src, name, prio = classify(id) table.insert(packs, { id = id, name = name, src = src, prio = prio, enabled = false, order = 0 }) end end
    table.sort(packs, function(a, b)
        if a.prio ~= b.prio then return a.prio < b.prio end
        if a.enabled ~= b.enabled then return a.enabled end
        return string.lower(a.name) < string.lower(b.name)
    end)
    return { type = "datapack", packs = packs, enabledCount = #enIds }
end

function CMD.getTargetState(name)
    if not S.targetCache[name] then
        S.targetCache[name] = {
            prev = nil, wasOnline = false, cycle = 0, smoothSpeed = 0,
            lastPos = nil, lastDimKey = "unknown", lastDimName = "Unknown", lastAttach = nil,
            heldAct = { kind = nil, item = nil, color = colors.lightGray, startTime = 0, untilTime = 0 },
            heavy = {
                maxHp = 20, modeKey = "unknown", modeColor = colors.lightGray,
                rawDim = "", dimKey = "unknown", dimName = "Unknown", dimColor = colors.lightGray,
                xpLevel = 0, xpProgress = 0, freezeVal = 0, effects = {},
                inventory = { armor = {}, hotbar = {}, bag = {}, bySlot = {}, usedSlots = 0, totalCount = 0 },
                wornBackpack = nil, heldDur = nil,
                stats = { atk = 0, drop = 0, chest = 0, craft = 0, trade = 0 }
            }
        }
    end
    return S.targetCache[name]
end

function CMD.collectPlayerPacket(targetName)
    local tc = CMD.getTargetState(targetName)
    local SEL = string.format('@a[name="%s",limit=1]', targetName)
    if not tc.wasOnline then
        if not CMD.exec("data get entity " .. SEL .. " Health") then
            return { type = "detail", target = targetName, online = false, lastPos = tc.lastPos, lastDimKey = tc.lastDimKey, lastDimName = tc.lastDimName }
        end
        tc.wasOnline, tc.cycle = true, 0
    end
    local doHeavy = (tc.cycle % C.HEAVY_MULT == 0)
    tc.cycle = tc.cycle + 1

    local R = {}
    local tasks = {
        function() R.okHp, R.lHp = CMD.exec("data get entity " .. SEL .. " Health") end,
        function() R.okAbs, R.lAbs = CMD.exec("data get entity " .. SEL .. " AbsorptionAmount") end,
        function() R.okFood, R.lFood = CMD.exec("data get entity " .. SEL .. " foodLevel") end,
        function() R.okSat, R.lSat = CMD.exec("data get entity " .. SEL .. " foodSaturationLevel") end,
        function() R.okPos, R.lPos = CMD.exec("data get entity " .. SEL .. " Pos") end,
        function() R.okRide = CMD.exec("data get entity " .. SEL .. " RootVehicle") end,
        function() R.okGlide, R.lGlide = CMD.exec("data get entity " .. SEL .. " FallFlying") end,
        function() R.okFly, R.lFly = CMD.exec("data get entity " .. SEL .. " abilities.flying") end,
        function() R.okGnd, R.lGnd = CMD.exec("data get entity " .. SEL .. " OnGround") end,
        function() R.okSleep, R.lSleep = CMD.exec("data get entity " .. SEL .. " SleepTimer") end,
        function() R.okHurt, R.lHurt = CMD.exec("data get entity " .. SEL .. " HurtTime") end,
        function() R.okAir, R.lAir = CMD.exec("data get entity " .. SEL .. " Air") end,
        function() R.okSel, R.lSel = CMD.exec("data get entity " .. SEL .. " SelectedItemSlot") end,
        function() R.isSwim = CMD.exec('execute as ' .. SEL .. ' if predicate {condition:"minecraft:entity_properties",entity:"this",predicate:{flags:{is_swimming:true}}}') end,
        function() R.inWater = CMD.exec("execute at " .. SEL .. " if block ~ ~ ~ minecraft:water") end,
        function() R.isSprint = CMD.exec('execute as ' .. SEL .. ' if predicate {condition:"minecraft:entity_properties",entity:"this",predicate:{flags:{is_sprinting:true}}}') end,
        function() R.isSneak = CMD.exec('execute as ' .. SEL .. ' if predicate {condition:"minecraft:entity_properties",entity:"this",predicate:{flags:{is_sneaking:true}}}') end
    }
    if doHeavy then
        table.insert(tasks, function() R.okMax, R.lMax = CMD.exec("attribute " .. SEL .. " minecraft:generic.max_health get") end)
        table.insert(tasks, function() R.okMode, R.lMode = CMD.exec("data get entity " .. SEL .. " playerGameType") end)
        table.insert(tasks, function() R.okDim, R.lDim = CMD.exec("data get entity " .. SEL .. " Dimension") end)
        table.insert(tasks, function() R.okLv, R.lLv = CMD.exec("data get entity " .. SEL .. " XpLevel") end)
        table.insert(tasks, function() R.okXpP, R.lXpP = CMD.exec("data get entity " .. SEL .. " XpP") end)
        table.insert(tasks, function() R.okFrz, R.lFrz = CMD.exec("data get entity " .. SEL .. " TicksFrozen") end)
        table.insert(tasks, function() R.okEff, R.lEff = CMD.exec("data get entity " .. SEL .. " active_effects") end)
        table.insert(tasks, function() R.okDur, R.lDur = CMD.exec('data get entity ' .. SEL .. ' SelectedItem.components."minecraft:damage"') end)
        table.insert(tasks, function() R.okInv, R.lInv = CMD.exec("data get entity " .. SEL .. " Inventory") end)
        table.insert(tasks, function() R.okAtt, R.lAtt = CMD.exec('data get entity ' .. SEL .. ' "neoforge:attachments"') end)
        table.insert(tasks, function() R.okAtk, R.lAtk = CMD.exec("scoreboard players get " .. SEL .. " cc_atk") end)
        table.insert(tasks, function() R.okDrp, R.lDrp = CMD.exec("scoreboard players get " .. SEL .. " cc_drop") end)
        table.insert(tasks, function() R.okChs, R.lChs = CMD.exec("scoreboard players get " .. SEL .. " cc_chest") end)
        table.insert(tasks, function() R.okCrf, R.lCrf = CMD.exec("scoreboard players get " .. SEL .. " cc_craft") end)
        table.insert(tasks, function() R.okTrd, R.lTrd = CMD.exec("scoreboard players get " .. SEL .. " cc_trade") end)
    end
    parallel.waitForAll(unpackFn(tasks))

    if not R.okHp then
        tc.wasOnline, tc.prev, tc.smoothSpeed, tc.lastAttach, tc.heldAct.untilTime = false, nil, 0, nil, 0
        return { type = "detail", target = targetName, online = false, lastPos = tc.lastPos, lastDimKey = tc.lastDimKey, lastDimName = tc.lastDimName }
    end

    local H = tc.heavy
    if doHeavy then
        local mhp = (R.okMax and P.num(R.lMax)) or H.maxHp
        H.maxHp = (mhp and mhp > 0) and mhp or 20
        H.modeKey, H.modeColor = P.gameMode(R.okMode and P.num(R.lMode) or -1)
        H.rawDim = (R.okDim and R.lDim:match('"([^"]+)"%s*$')) or H.rawDim
        H.dimKey, H.dimName, H.dimColor = P.dim(H.rawDim)
        H.xpLevel = (R.okLv and P.num(R.lLv)) or 0
        H.xpProgress = (R.okXpP and P.num(R.lXpP)) or 0
        H.freezeVal = (R.okFrz and P.num(R.lFrz)) or 0
        H.effects = R.okEff and P.effects(R.lEff) or {}
        H.inventory = R.okInv and P.inventory(R.lInv) or { armor = {}, hotbar = {}, bag = {}, bySlot = {}, usedSlots = 0, totalCount = 0 }
        H.heldDur = R.okDur and P.num(R.lDur) or nil
        if R.okAtt then
            if R.lAtt ~= tc.lastAttach then tc.lastAttach = R.lAtt H.wornBackpack = P.wornBackpack(R.lAtt) end
        else tc.lastAttach, H.wornBackpack = nil, nil end
        H.stats = { atk = P.score(R.okAtk, R.lAtk), drop = P.score(R.okDrp, R.lDrp), chest = P.score(R.okChs, R.lChs), craft = P.score(R.okCrf, R.lCrf), trade = P.score(R.okTrd, R.lTrd) }
    end

    local pos = (R.okPos and P.pos(R.lPos)) or { 0, 0, 0 }
    local hp = P.num(R.lHp) or 0
    local food = (R.okFood and P.num(R.lFood)) or 0
    local sat = (R.okSat and P.num(R.lSat)) or 0
    local selSlot = (R.okSel and P.num(R.lSel)) or 0
    if tc.prev and selSlot ~= tc.prev.slot then tc.cycle = 0 end

    tc.lastPos, tc.lastDimKey, tc.lastDimName = pos, H.dimKey, H.dimName
    local held = H.inventory.bySlot[selSlot]
    local sleepT = (R.okSleep and P.num(R.lSleep)) or 0
    local hurtT = (R.okHurt and P.num(R.lHurt)) or 0
    local airV = (R.okAir and P.num(R.lAir)) or 300
    local now = U.now()

    local hDist, dy = 0, 0
    if tc.prev and tc.prev.dim == H.rawDim then
        local dt = now - tc.prev.time
        if dt > 0.03 and dt < 10 then
            local dx, dz = pos[1] - tc.prev.pos[1], pos[3] - tc.prev.pos[3]
            dy = pos[2] - tc.prev.pos[2]
            hDist = math.sqrt(dx * dx + dz * dz)
            local inst = hDist / dt
            tc.smoothSpeed = (hDist < 0.005) and 0 or ((tc.smoothSpeed > 0) and (tc.smoothSpeed * 0.45 + inst * 0.55) or inst)
        end
    else tc.smoothSpeed = 0 end

    local onGnd = (not R.okGnd) or (P.num(R.lGnd) == 1)
    local stKey, stCol
    if sleepT > 0 then stKey, stCol = "SLEEPING", colors.purple
    elseif R.okRide then stKey, stCol = "RIDING", colors.orange
    elseif R.okGlide and P.num(R.lGlide) == 1 then stKey, stCol = "GLIDING", colors.cyan
    elseif R.okFly and P.num(R.lFly) == 1 then stKey, stCol = "FLYING", colors.lightBlue
    elseif R.isSwim then stKey, stCol = "SWIMMING", colors.blue
    elseif R.inWater then stKey, stCol = (hDist > 0.015 and "SWIMMING" or "IN_WATER"), colors.lightBlue
    elseif R.isSprint then stKey, stCol = "SPRINTING", colors.yellow
    elseif R.isSneak then stKey, stCol = "SNEAKING", colors.purple
    elseif (not onGnd) and math.abs(dy) > 0.04 then stKey, stCol = (dy > 0 and "JUMPING" or "FALLING"), colors.magenta
    elseif hDist > 0.015 then stKey, stCol = "WALKING", colors.lime
    else stKey, stCol = "IDLE", colors.lightGray end

    local nk, ni, nc = nil, nil, nil
    if hurtT > 0 or (tc.prev and hp < tc.prev.hp - 0.1) then nk, nc = "HURT", colors.red
    elseif tc.prev then
        local pv = tc.prev
        local sameH = held and pv.heldId == held.id and selSlot == pv.slot
        local hName = held and held.name or nil
        if H.stats.atk > pv.stats.atk then nk, ni, nc = "ATK", hName, colors.red
        elseif food > pv.food or (sat > pv.sat + 0.5 and food >= pv.food) then nk, nc = "EAT", colors.lime
        elseif H.stats.trade > pv.stats.trade then nk, nc = "TRADE", colors.yellow
        elseif H.stats.craft > pv.stats.craft then nk, nc = "CRAFT", colors.cyan
        elseif H.stats.chest > pv.stats.chest then nk, nc = "CHEST", colors.cyan
        elseif H.stats.drop > pv.stats.drop then nk, nc = "DROP", colors.orange
        elseif doHeavy and sameH and H.heldDur and H.heldDur > (pv.heldDur or 0) then nk, ni, nc = "MINE", hName, colors.yellow
        elseif doHeavy and sameH and pv.heldCnt and held.count < pv.heldCnt then nk, ni, nc = "PLACE", hName, colors.yellow
        elseif H.xpLevel > pv.xpLevel or (H.xpLevel == pv.xpLevel and H.xpProgress > pv.xpProgress + 0.005) then nk, nc = "XP", colors.lime
        elseif doHeavy and H.inventory.totalCount > pv.totCnt then nk, nc = "PICKUP", colors.lightBlue end
    end
    if nk then
        if tc.heldAct.kind ~= nk or now > tc.heldAct.untilTime then tc.heldAct.startTime = now end
        tc.heldAct.kind, tc.heldAct.item, tc.heldAct.color, tc.heldAct.untilTime = nk, ni, nc, now + C.ACTION_HOLD
    end

    local actKey, actItem, actPct, actStreak = "IDLE", nil, nil, nil
    local actCol, actProg, actPCol = colors.lightGray, nil, colors.yellow
    if sleepT > 0 then
        local pct = math.min(1, sleepT / 100)
        actKey, actPct, actCol, actProg, actPCol = "SLEEP", math.floor(pct * 100), colors.purple, pct, colors.purple
    elseif H.freezeVal > 0 then
        local pct = math.min(1, H.freezeVal / 140)
        actKey, actPct, actCol, actProg, actPCol = "FREEZE", math.floor(pct * 100), colors.lightBlue, pct, colors.lightBlue
    elseif airV < 300 then
        local pct = math.max(0, math.min(1, airV / 300))
        actKey, actPct, actCol, actProg = "OXYGEN", math.floor(pct * 100), (pct < 0.3 and colors.red or colors.cyan), pct
        actPCol = actCol
    elseif tc.heldAct.kind and now <= tc.heldAct.untilTime then
        local sk = now - tc.heldAct.startTime
        actKey, actItem, actCol = tc.heldAct.kind, tc.heldAct.item, tc.heldAct.color
        if sk >= 0.8 then actStreak = sk end
        actProg = math.max(0, tc.heldAct.untilTime - now) / C.ACTION_HOLD
        actPCol = tc.heldAct.color
    elseif held then actKey, actItem, actCol = "HOLD", held.name, colors.white end

    tc.prev = {
        time = now, pos = pos, dim = H.rawDim, hp = hp, food = food, sat = sat,
        xpLevel = H.xpLevel, xpProgress = H.xpProgress, slot = selSlot,
        heldId = held and held.id or nil, heldCnt = held and held.count or nil,
        heldDur = H.heldDur, totCnt = H.inventory.totalCount,
        stats = { atk = H.stats.atk, drop = H.stats.drop, chest = H.stats.chest, craft = H.stats.craft, trade = H.stats.trade }
    }

    local wornBp = H.wornBackpack
    if not wornBp and H.inventory.armor[102] and H.inventory.armor[102].isBackpack then wornBp = H.inventory.armor[102] end

    local pkt = {
        type = "detail", online = true, target = targetName,
        hp = hp, maxHp = H.maxHp, absorption = (R.okAbs and P.num(R.lAbs)) or 0,
        food = food, saturation = sat, modeKey = H.modeKey, modeColor = H.modeColor,
        pos = pos, dimKey = H.dimKey, dimName = H.dimName, dimColor = H.dimColor,
        xpLevel = H.xpLevel, xpProgress = H.xpProgress, stateKey = stKey, stateColor = stCol, speed = tc.smoothSpeed,
        actKey = actKey, actItem = actItem, actPct = actPct, actStreak = actStreak,
        actionColor = actCol, actProgress = actProg, actProgColor = actPCol,
        selectedSlot = selSlot, hasHeavy = doHeavy
    }
    if doHeavy then pkt.effects, pkt.inventory, pkt.wornBackpack = H.effects, H.inventory, wornBp end
    return pkt
end

-- ================= [管理操作执行] =================

function CMD.runPlayerAdmin(targetName, action, ownerName, lang)
    if not U.validPlayerName(targetName) then return false, U.tr(lang, "err_invalid") end
    local sel = string.format('@a[name="%s",limit=1]', targetName)
    local ok, isOpOnly = false, (action == "op" or action == "deop" or action == "kick" or action == "ban")

    if action == "tp_to" then
        if not U.validPlayerName(ownerName) then return false, U.tr(lang, "err_invalid") end
        ok = CMD.exec("tp " .. string.format('@a[name="%s",limit=1]', ownerName) .. " " .. sel)
    elseif action == "kill" then ok = CMD.exec("kill " .. sel)
    elseif action == "heal" then
        local o1 = CMD.exec("effect give " .. sel .. " minecraft:instant_health 1 10 true")
        local o2 = CMD.exec("effect give " .. sel .. " minecraft:saturation 1 20 true")
        ok = o1 or o2
    elseif action == "gm_s" then ok = CMD.exec("gamemode survival " .. sel)
    elseif action == "gm_c" then ok = CMD.exec("gamemode creative " .. sel)
    elseif action == "gm_sp" then ok = CMD.exec("gamemode spectator " .. sel)
    elseif action == "clr_eff" then ok = CMD.exec("effect clear " .. sel)
    elseif action == "glow" then ok = CMD.exec("effect give " .. sel .. " minecraft:glowing 60 0 true")
    elseif action == "op" then ok = CMD.exec("op " .. targetName)
    elseif action == "deop" then ok = CMD.exec("deop " .. targetName)
    elseif action == "kick" then ok = CMD.exec("kick " .. targetName)
    elseif action == "ban" then ok = CMD.exec("ban " .. targetName)
    else return false, U.tr(lang, "err_invalid") end

    if ok then return true, U.tr(lang, "ok_" .. action, targetName) end
    return false, U.tr(lang, isOpOnly and "err_perm" or "err_cmd")
end

function CMD.runWorldCmd(action, lang)
    local map = {
        time_day = "time set day", time_noon = "time set noon",
        time_night = "time set night", time_mid = "time set midnight",
        weather_clear = "weather clear", weather_rain = "weather rain", weather_thun = "weather thunder",
        diff_peace = "difficulty peaceful", diff_easy = "difficulty easy",
        diff_norm = "difficulty normal", diff_hard = "difficulty hard"
    }
    local cmd = map[action]
    if not cmd then return false, U.tr(lang, "err_invalid") end
    local ok = CMD.exec(cmd)
    if ok then return true, U.tr(lang, "ok_" .. action) end
    return false, U.tr(lang, "err_cmd")
end

function CMD.runToggleRule(ruleName, newVal, lang)
    local valid = false
    for _, r in ipairs(C.GAMERULES) do if r == ruleName then valid = true break end end
    if not valid then return false, U.tr(lang, "err_invalid") end
    local ok = CMD.exec("gamerule " .. ruleName .. " " .. (newVal and "true" or "false"))
    return ok, ok and "" or U.tr(lang, "err_cmd")
end

function CMD.runDatapackToggle(packId, enable, lang)
    if type(packId) ~= "string" or packId == "" or packId:find('["\r\n]') then return false, U.tr(lang, "err_invalid") end
    local ok = CMD.exec(string.format('datapack %s "%s"', enable and "enable" or "disable", packId), 5.0)
    local shortName = packId:gsub("^file/", "")
    shortName = shortName:gsub("%.zip$", "")
    if ok then return true, U.tr(lang, enable and "ok_dp_en" or "ok_dp_dis", shortName) end
    return false, U.tr(lang, "err_dp")
end

function CMD.fetchOwnerPos(ownerName, lang)
    if not U.validPlayerName(ownerName) then return false, U.tr(lang, "err_invalid") end
    local sel = string.format('@a[name="%s",limit=1]', ownerName)
    local okPos, lPos, okDim, lDim
    parallel.waitForAll(
        function() okPos, lPos = CMD.exec("data get entity " .. sel .. " Pos") end,
        function() okDim, lDim = CMD.exec("data get entity " .. sel .. " Dimension") end
    )
    if not okPos then
        return false, U.tr(lang, "err_wp_offline")
    end
    local pos = P.pos(lPos)
    if not pos then
        return false, U.tr(lang, "err_cmd")
    end
    local rawDim = (okDim and lDim and lDim:match('"([^"]+)"%s*$')) or "minecraft:overworld"
    local dimKey, dimName = P.dim(rawDim)
    return true, {
        x = pos[1], y = pos[2], z = pos[3],
        dimId = rawDim, dimKey = dimKey, dimName = dimName
    }
end

function CMD.runWaypointTp(ownerName, dimId, x, y, z, wpName, lang)
    if not U.validPlayerName(ownerName) then return false, U.tr(lang, "err_invalid") end
    x, y, z = tonumber(x), tonumber(y), tonumber(z)
    if not x or not y or not z then return false, U.tr(lang, "err_invalid") end
    if math.abs(x) > 30000000 or math.abs(z) > 30000000 or y < -2048 or y > 4096 then
        return false, U.tr(lang, "err_invalid")
    end
    dimId = tostring(dimId or "minecraft:overworld")
    if not dimId:match("^[%w_%-%.]+:[%w_%-%./]+$") then
        return false, U.tr(lang, "err_invalid")
    end
    local sel = string.format('@a[name="%s",limit=1]', ownerName)
    local cmd = string.format("execute in %s run tp %s %.2f %.2f %.2f", dimId, sel, x, y, z)
    local ok = CMD.exec(cmd)
    if ok then
        local lbl = (type(wpName) == "string" and wpName ~= "") and wpName or string.format("%d,%d,%d", math.floor(x), math.floor(y), math.floor(z))
        return true, U.tr(lang, "ok_wp_tp", lbl)
    end
    return false, U.tr(lang, "err_cmd")
end


function CMD.sendSmsChatNotify(targetPlayer, fromCid, fromOwner, preview, lang)
    if not U.validPlayerName(targetPlayer) then return end
    local sel = string.format('@a[name="%s",limit=1]', targetPlayer)
    local pEsc = U.jsonEscapeAscii(tostring(preview or ""), 50)
    local ownTag = (type(fromOwner) == "string" and fromOwner ~= "") and (" (" .. U.jsonEscapeAscii(fromOwner) .. ")") or ""
    local hdrTxt
    if lang == "en" then
        hdrTxt = string.format("New SMS from #%d%s: ", fromCid, ownTag)
    elseif lang == "zh_hk" then
        hdrTxt = string.format("\\u6536\\u5230\\u4f86\\u81ea\\u7d42\\u7aef #%d%s \\u7684\\u65b0\\u8a0a\\u606f\\uff1a", fromCid, ownTag)
    else
        hdrTxt = string.format("\\u6536\\u5230\\u6765\\u81ea\\u7ec8\\u7aef #%d%s \\u7684\\u65b0\\u77ed\\u4fe1\\uff1a", fromCid, ownTag)
    end
    local j = string.format(
        '["",{"text":"[Stealth OS] ","color":"aqua","bold":true},{"text":"%s","color":"green"},{"text":"%s","color":"white"}]',
        hdrTxt, pEsc
    )
    pcall(commands.execAsync, "tellraw " .. sel .. " " .. j)
end

function CMD.sendCopyChat(targetPlayer, text, lang)
    if not U.validPlayerName(targetPlayer) then return end
    local sel = string.format('@a[name="%s",limit=1]', targetPlayer)
    local tEsc = U.jsonEscapeAscii(tostring(text or ""), 160)
    local btnTxt = (lang == "en") and "[Click to Copy]" or ((lang == "zh_hk") and "[\\u9ede\\u64ca\\u8907\\u88fd]" or "[\\u70b9\\u51fb\\u590d\\u5236]")
    local j = string.format(
        '["",{"text":"[Stealth OS] ","color":"aqua","bold":true},{"text":"%s ","color":"yellow","bold":true,"clickEvent":{"action":"copy_to_clipboard","value":"%s"}},{"text":"%s","color":"white","clickEvent":{"action":"copy_to_clipboard","value":"%s"}}]',
        btnTxt, tEsc, tEsc, tEsc
    )
    pcall(commands.execAsync, "tellraw " .. sel .. " " .. j)
end

function CMD.sendFcChatNotify(targetPlayer, fromUser, text, mode, lang)
    if not U.validPlayerName(targetPlayer) then return end
    local sel = string.format('@a[name="%s",limit=1]', targetPlayer)
    local uEsc = U.jsonEscapeAscii(tostring(fromUser or "?"))
    local tEsc = U.jsonEscapeAscii(tostring(text or ""), 60)
    if mode == true or mode == "invite" then
        local msgPart
        if lang == "en" then
            msgPart = string.format("%s invited you to download & register FlashChat in App Store!", uEsc)
        elseif lang == "zh_hk" then
            msgPart = string.format("%s \\u9080\\u8acb\\u4f60\\u65bc\\u61c9\\u7528\\u5546\\u5e97\\u4e0b\\u8f09\\u4e26\\u8a3b\\u518a\\u3010\\u9583\\u804a\\u3011\\uff01", uEsc)
        else
            msgPart = string.format("%s \\u9080\\u8bf7\\u4f60\\u5728\\u5e94\\u7528\\u5546\\u5e97\\u4e0b\\u8f7d\\u5e76\\u6ce8\\u518c\\u3010\\u95ea\\u804a\\u3011\\uff01", uEsc)
        end
        local j = string.format('["",{"text":"[FlashChat] ","color":"light_purple","bold":true},{"text":"%s","color":"yellow"}]', msgPart)
        pcall(commands.execAsync, "tellraw " .. sel .. " " .. j)
    elseif mode == "request" then
        local msgPart
        if lang == "en" then
            msgPart = string.format("%s sent you a friend request! Open FlashChat to review.", uEsc)
        elseif lang == "zh_hk" then
            msgPart = string.format("%s \\u5411\\u4f60\\u767c\\u9001\\u4e86\\u597d\\u53cb\\u7533\\u8acb\\uff01\\u8acb\\u6253\\u958b\\u3010\\u9583\\u804a\\u3011\\u8655\\u7406\\u3002", uEsc)
        else
            msgPart = string.format("%s \\u5411\\u4f60\\u53d1\\u9001\\u4e86\\u597d\\u53cb\\u7533\\u8bf7\\uff01\\u8bf7\\u6253\\u5f00\\u3010\\u95ea\\u804a\\u3011\\u5904\\u7406\\u3002", uEsc)
        end
        local j = string.format('["",{"text":"[FlashChat] ","color":"light_purple","bold":true},{"text":"%s","color":"gold"}]', msgPart)
        pcall(commands.execAsync, "tellraw " .. sel .. " " .. j)
    else
        local hdrTxt = (lang == "en") and (uEsc .. ": ") or (uEsc .. "\\uff1a")
        local j = string.format(
            '["",{"text":"[FlashChat] ","color":"light_purple","bold":true},{"text":"%s","color":"yellow"},{"text":"%s","color":"white"}]',
            hdrTxt, tEsc
        )
        pcall(commands.execAsync, "tellraw " .. sel .. " " .. j)
    end
end

-- ================= [网络与权限校验] =================

function NET.send(devId, pkt)
    U.ensureModemOpen()
    pcall(rednet.send, devId, pkt, C.PROTOCOL)
    S.sentCount = S.sentCount + 1
end

function NET.pushAuthState(devId, includePlayers)
    local d = S.devices[devId]
    local pkt
    if not d then
        pkt = {
            type = "auth_state", status = "unregistered",
            nodeId = S.cfg.nodeId, serverName = S.cfg.serverName, adminMcId = S.cfg.adminMcId
        }
    else
        pkt = {
            type = "auth_state", status = d.status, owner = d.owner, apps = d.apps,
            isMaster = (d.isMaster == true), lang = d.lang,
            nodeId = S.cfg.nodeId, serverName = S.cfg.serverName, adminMcId = S.cfg.adminMcId
        }
    end
    if includePlayers then pkt.onlinePlayers = CMD.fetchOnlinePlayers() end
    NET.send(devId, pkt)
end

function NET.hasApp(devId, appName)
    local d = S.devices[devId]
    if not d or d.status ~= "active" then return false end
    if appName == "master" then return d.isMaster == true end
    if appName == "any" then return true end
    return d.apps and d.apps[appName] == true
end

function NET.pushDevicesToMasters()
    local pkt = { type = "devices", devices = U.buildDeviceList() }
    for id, d in pairs(S.devices) do
        if d.status == "active" and d.isMaster then
            local sess = S.sessions[id]
            if sess and (U.now() - sess.lastSeen) < C.SESSION_TTL then NET.send(id, pkt) end
        end
    end
end


function NET.flushSmsQueue(devId)
    local key = tostring(devId)
    local q = S.smsQueue[key]
    if type(q) ~= "table" or #q == 0 then return end
    for _, pkt in ipairs(q) do
        NET.send(devId, pkt)
    end
end

function NET.handleMessage(sid, msg)
    if type(msg) ~= "table" or type(msg.type) ~= "string" then return end
    local t = msg.type
    local now = U.now()
    local lang = U.devLang(sid, msg.lang)
    local adminName = U.adminName()

    -- 便携端节点发现探测
    if t == "probe" then
        NET.send(sid, {
            type = "probe_ack",
            nodeId = S.cfg.nodeId,
            serverName = S.cfg.serverName,
            adminMcId = adminName,
            serverCid = os.getComputerID(),
            version = C.VERSION
        })
        return
    end

    if t == "hello" then
        local d = S.devices[sid]
        if d then
            local changed = false
            if msg.lang then d.lang = U.normLang(msg.lang) end
            if type(msg.cloudUser) == "string" and msg.cloudUser ~= "" and d.cloudUser ~= msg.cloudUser then
                d.cloudUser = msg.cloudUser
                changed = true
            end
            if type(msg.cloudEmail) == "string" and msg.cloudEmail ~= "" and d.cloudEmail ~= msg.cloudEmail then
                d.cloudEmail = msg.cloudEmail
                changed = true
            end
            if changed then U.saveDevices() end
        end
        NET.pushAuthState(sid, msg.needPlayers == true)
        if NET.hasApp(sid, "sms") then NET.flushSmsQueue(sid) end
        return
    end

    if t == "req_players" then
        NET.send(sid, { type = "player_choices", players = CMD.fetchOnlinePlayers() })
        return
    end

    if t == "set_lang" then
        if S.devices[sid] then S.devices[sid].lang = U.normLang(msg.lang) U.saveDevices() end
        return
    end

    if t == "register_tablet" then
        local pCid = tonumber(msg.pairedPocketCid)
        local pOwn = string.lower(tostring(msg.owner or ""))
        local cUser = string.lower(tostring(msg.cloudUser or ""))
        local matchedId, matchedDev = nil, nil

        if pCid and S.devices[pCid] and S.devices[pCid].status == "active" then
            matchedId, matchedDev = pCid, S.devices[pCid]
        else
            for id, d in pairs(S.devices) do
                if type(d) == "table" and d.status == "active" then
                    local dcu = string.lower(tostring(d.cloudUser or ""))
                    local dow = string.lower(tostring(d.owner or ""))
                    if (cUser ~= "" and dcu == cUser) or (pOwn ~= "" and dow == pOwn) then
                        matchedId, matchedDev = id, d
                        break
                    end
                end
            end
        end

        if not matchedDev then
            local errMsg = (lang == "en") and "Bind your paired Pocket to this Local Node first!"
                or ((lang == "zh_hk") and "請先於綁定的手機端連線此本機節點！" or "请先在绑定的手机端连接此本地节点！")
            NET.send(sid, { type = "tablet_reg_res", ok = false, msg = errMsg })
            return
        end

        local appsCopy = {}
        for ak, av in pairs(matchedDev.apps or U.defaultApps(matchedDev.isMaster == true)) do
            appsCopy[ak] = (av == true)
        end
        S.devices[sid] = {
            owner = matchedDev.owner,
            status = "active",
            isMaster = (matchedDev.isMaster == true),
            isTablet = true,
            pairedPocketCid = matchedId,
            cloudUser = msg.cloudUser or matchedDev.cloudUser,
            cloudEmail = msg.cloudEmail or matchedDev.cloudEmail,
            apps = appsCopy,
            lang = lang
        }
        U.saveDevices()
        local okMsg = (lang == "en") and ("Tablet bound via Pocket #" .. tostring(matchedId))
            or ((lang == "zh_hk") and ("平板已繼承手機 #" .. tostring(matchedId) .. " 權限綁定！") or ("平板已继承手机 #" .. tostring(matchedId) .. " 权限绑定！"))
        NET.send(sid, { type = "tablet_reg_res", ok = true, msg = okMsg })
        NET.pushAuthState(sid, false)
        NET.pushDevicesToMasters()
        return
    end

    if t == "register" then
        local owner = msg.owner
        if not U.validPlayerName(owner) then
            NET.send(sid, { type = "reg_res", ok = false, msg = U.tr(lang, "err_name") })
            return
        end
        local canonical = U.isMasterName(owner) and adminName or owner
        local code = U.genOtp8()
        local sent, exactName, isOffline = CMD.sendOtpChat(canonical, code, "chat_reg", lang)
        if not sent then
            local errMsg = isOffline and U.tr(lang, "err_offline", exactName) or U.tr(lang, "err_send_fail")
            NET.send(sid, { type = "reg_res", ok = false, msg = errMsg })
            return
        end
        local finalOwner = U.isMasterName(exactName) and adminName or exactName
        S.otps[sid] = { code = code, purpose = "reg_owner", expires = now + C.OTP_TTL, owner = finalOwner, lang = lang }
        NET.send(sid, { type = "reg_res", ok = true, needOtp = true, owner = finalOwner, ttl = C.OTP_TTL, msg = U.tr(lang, "otp_sent", finalOwner) })
        return
    end

    if t == "resend_otp" then
        local rec = S.otps[sid]
        local targetOwner = (rec and rec.purpose == msg.purpose and rec.owner) or nil
        if not targetOwner and msg.purpose == "reg_owner" and U.validPlayerName(msg.owner) then
            targetOwner = U.isMasterName(msg.owner) and adminName or msg.owner
        end
        if not targetOwner then
            NET.send(sid, { type = "otp_sent", purpose = msg.purpose, ok = false, msg = U.tr(lang, "err_no_otp") })
            return
        end
        local lblMap = { reg_owner = "chat_reg", pin = "chat_pin", owner = "chat_owner", new_owner_otp = "chat_new_owner" }
        local code = U.genOtp8()
        local sent, exactName, isOffline = CMD.sendOtpChat(targetOwner, code, lblMap[msg.purpose] or "chat_reg", lang)
        if not sent then
            local errMsg = isOffline and U.tr(lang, "err_offline", exactName) or U.tr(lang, "err_send_fail")
            NET.send(sid, { type = "otp_sent", purpose = msg.purpose, ok = false, msg = errMsg })
            return
        end
        local finalOwner = U.isMasterName(exactName) and adminName or exactName
        S.otps[sid] = { code = code, purpose = msg.purpose, expires = now + C.OTP_TTL, owner = finalOwner, lang = lang }
        NET.send(sid, { type = "otp_sent", purpose = msg.purpose, ok = true, ttl = C.OTP_TTL, owner = finalOwner, msg = U.tr(lang, "otp_sent", finalOwner) })
        return
    end

    if t == "verify_otp" then
        local rec = S.otps[sid]
        if not rec or rec.purpose ~= msg.purpose then
            NET.send(sid, { type = "otp_res", purpose = msg.purpose, ok = false, msg = U.tr(lang, "err_no_otp") })
            return
        end
        if now > rec.expires then
            NET.send(sid, { type = "otp_res", purpose = msg.purpose, ok = false, msg = U.tr(lang, "err_expired") })
            return
        end
        if tostring(msg.code or "") ~= rec.code then
            NET.send(sid, { type = "otp_res", purpose = msg.purpose, ok = false, msg = U.tr(lang, "err_wrong_otp") })
            return
        end

        local purp, targetOwner, recLang = rec.purpose, rec.owner, rec.lang or lang
        S.otps[sid] = nil

        if purp == "reg_owner" or purp == "new_owner_otp" then
            if U.isMasterName(targetOwner) then
                S.devices[sid] = { owner = adminName, status = "active", isMaster = true, apps = U.defaultApps(true), lang = recLang }
                U.saveDevices()
                NET.send(sid, { type = "otp_res", purpose = purp, ok = true, isMaster = true, owner = adminName, msg = U.tr(recLang, "ok_master") })
                NET.pushAuthState(sid, false)
                NET.pushDevicesToMasters()
            else
                local keepApps = (purp == "new_owner_otp" and S.devices[sid] and S.devices[sid].apps) or U.defaultApps(false)
                S.devices[sid] = { owner = targetOwner, status = "pending", isMaster = false, apps = keepApps, lang = recLang }
                U.saveDevices()
                NET.send(sid, { type = "otp_res", purpose = purp, ok = true, isMaster = false, pending = true, owner = targetOwner, msg = U.tr(recLang, "ok_pending", adminName) })
                NET.pushAuthState(sid, false)
                NET.pushDevicesToMasters()
                CMD.notifyMasterPending(sid, targetOwner)
            end
        elseif purp == "pin" or purp == "owner" then
            if purp == "owner" then S.otps[sid] = { code = "VERIFIED", purpose = "owner_ready", expires = now + 120, lang = recLang } end
            NET.send(sid, { type = "otp_res", purpose = purp, ok = true, msg = U.tr(recLang, "ok_verified") })
        end
        return
    end

    if t == "req_otp" then
        local d = S.devices[sid]
        if not d or d.status ~= "active" then NET.pushAuthState(sid, false) return end
        local purp = msg.purpose
        if purp ~= "pin" and purp ~= "owner" then return end
        local code = U.genOtp8()
        local sent, exactName, isOffline = CMD.sendOtpChat(d.owner, code, (purp == "pin") and "chat_pin" or "chat_owner", lang)
        if not sent then
            local errMsg = isOffline and U.tr(lang, "err_offline", exactName) or U.tr(lang, "err_send_fail")
            NET.send(sid, { type = "otp_sent", purpose = purp, ok = false, msg = errMsg })
            return
        end
        S.otps[sid] = { code = code, purpose = purp, expires = now + C.OTP_TTL, owner = exactName, lang = lang }
        NET.send(sid, { type = "otp_sent", purpose = purp, ok = true, ttl = C.OTP_TTL, owner = exactName, msg = U.tr(lang, "otp_sent", exactName) })
        return
    end

    if t == "commit_owner" then
        local rec = S.otps[sid]
        if not rec or rec.purpose ~= "owner_ready" or now > rec.expires then
            NET.send(sid, { type = "owner_res", ok = false, msg = U.tr(lang, "err_expired") })
            return
        end
        local newOwner = msg.newOwner
        if not U.validPlayerName(newOwner) then
            NET.send(sid, { type = "owner_res", ok = false, msg = U.tr(lang, "err_name") })
            return
        end
        local canonical = U.isMasterName(newOwner) and adminName or newOwner
        local code = U.genOtp8()
        local sent, exactName, isOffline = CMD.sendOtpChat(canonical, code, "chat_new_owner", lang)
        if not sent then
            local errMsg = isOffline and U.tr(lang, "err_offline", exactName) or U.tr(lang, "err_send_fail")
            NET.send(sid, { type = "owner_res", ok = false, msg = errMsg })
            return
        end
        local finalOwner = U.isMasterName(exactName) and adminName or exactName
        S.otps[sid] = { code = code, purpose = "new_owner_otp", expires = now + C.OTP_TTL, owner = finalOwner, lang = lang }
        NET.send(sid, { type = "owner_res", ok = true, needNewOtp = true, owner = finalOwner, ttl = C.OTP_TTL, msg = U.tr(lang, "otp_sent", finalOwner) })
        return
    end

    if not NET.hasApp(sid, "any") then NET.pushAuthState(sid, false) return end

    if t == "hb" or t == "mode" or t == "select" then
        local mode = msg.mode or (t == "select" and "detail" or "desktop")
        local target = (mode == "detail") and msg.player or nil
        if (mode == "list" or mode == "detail") and not NET.hasApp(sid, "player") then mode, target = "desktop", nil end
        if mode == "world" and not NET.hasApp(sid, "world") then mode = "desktop" end
        if mode == "rules" and not NET.hasApp(sid, "rules") then mode = "desktop" end
        if mode == "datapack" and not NET.hasApp(sid, "datapack") then mode = "desktop" end
        if mode == "devices" and not NET.hasApp(sid, "master") then mode = "desktop" end

        local prevS = S.sessions[sid]
        local changed = (not prevS) or (prevS.mode ~= mode) or (prevS.target ~= target)
        S.sessions[sid] = { mode = mode, target = target, lastSeen = now }
        if t == "hb" then
            NET.send(sid, { type = "hb_ack", t = msg.t, nodeId = S.cfg.nodeId })
        end
        if changed then
            if S.lastPoll[mode] then S.lastPoll[mode] = 0 end
            if mode == "detail" and target then CMD.getTargetState(target).cycle = 0 end
            os.queueEvent("wake_poll")
        end
        return
    end

    if t == "dev_approve" or t == "dev_reject" or t == "dev_delete" then
        if not NET.hasApp(sid, "master") then NET.send(sid, { type = "dev_res", ok = false, msg = U.tr(lang, "err_master") }) return end
        local tid = tonumber(msg.targetId)
        local td = tid and S.devices[tid]
        if not td then NET.send(sid, { type = "dev_res", ok = false, msg = U.tr(lang, "err_notfound") }) return end
        if t == "dev_approve" then
            local cleanApps = {}
            for _, k in ipairs(C.APP_KEYS) do cleanApps[k] = (type(msg.apps) == "table" and msg.apps[k] == true) end
            td.apps, td.status = cleanApps, "active"
            U.saveDevices()
            NET.pushAuthState(tid, false)
            NET.send(sid, { type = "dev_res", ok = true, msg = U.tr(lang, "ok_approved", tid) })
        elseif t == "dev_reject" then
            if tid == sid then NET.send(sid, { type = "dev_res", ok = false, msg = U.tr(lang, "err_self_rev") }) return end
            td.status, S.sessions[tid] = "rejected", nil
            U.saveDevices()
            NET.pushAuthState(tid, false)
            NET.send(sid, { type = "dev_res", ok = true, msg = U.tr(lang, "ok_revoked", tid) })
        elseif t == "dev_delete" then
            if tid == sid then NET.send(sid, { type = "dev_res", ok = false, msg = U.tr(lang, "err_self_del") }) return end
            S.devices[tid], S.sessions[tid] = nil, nil
            U.saveDevices()
            NET.pushAuthState(tid, false)
            NET.send(sid, { type = "dev_res", ok = true, msg = U.tr(lang, "ok_deleted", tid) })
        end
        NET.pushDevicesToMasters()
        S.lastPoll.desktop = 0
        os.queueEvent("wake_poll")
        return
    end

    if t == "admin" then
        if not NET.hasApp(sid, "player") then NET.send(sid, { type = "admin_res", ok = false, msg = U.tr(lang, "err_disabled") }) return end
        local ok, resMsg = CMD.runPlayerAdmin(msg.player, msg.action, S.devices[sid].owner, lang)
        NET.send(sid, { type = "admin_res", ok = ok, msg = resMsg })
        if msg.player then CMD.getTargetState(msg.player).cycle = 0 end
        os.queueEvent("wake_poll")
        return
    end

    if t == "world_cmd" then
        if not NET.hasApp(sid, "world") then NET.send(sid, { type = "world_res", ok = false, msg = U.tr(lang, "err_disabled") }) return end
        local ok, resMsg = CMD.runWorldCmd(msg.action, lang)
        NET.send(sid, { type = "world_res", ok = ok, msg = resMsg })
        S.lastPoll.world = 0
        os.queueEvent("wake_poll")
        return
    end

    if t == "toggle_rule" then
        if not NET.hasApp(sid, "rules") then NET.send(sid, { type = "rule_res", ok = false, msg = U.tr(lang, "err_disabled") }) return end
        local nv = (msg.value == true)
        local ok, resMsg = CMD.runToggleRule(msg.rule, nv, lang)
        NET.send(sid, { type = "rule_res", ok = ok, rule = msg.rule, value = nv, msg = resMsg })
        S.lastPoll.rules = 0
        os.queueEvent("wake_poll")
        return
    end

    if t == "dp_toggle" then
        if not NET.hasApp(sid, "datapack") then NET.send(sid, { type = "dp_res", ok = false, msg = U.tr(lang, "err_disabled") }) return end
        local ok, resMsg = CMD.runDatapackToggle(msg.id, msg.enable == true, lang)
        NET.send(sid, { type = "dp_res", ok = ok, msg = resMsg })
        S.lastPoll.datapack = 0
        os.queueEvent("wake_poll")
        return
    end

    if t == "dp_reload" then
        if not NET.hasApp(sid, "datapack") then NET.send(sid, { type = "dp_res", ok = false, msg = U.tr(lang, "err_disabled") }) return end
        S.reloadUntil = now + 5.0
        NET.send(sid, { type = "dp_res", ok = true, msg = U.tr(lang, "reloading") })
        pcall(commands.execAsync, "reload")
        return
    end

    if t == "wp_get_pos" then
        if not NET.hasApp(sid, "waypoints") then NET.send(sid, { type = "wp_pos", ok = false, msg = U.tr(lang, "err_disabled") }) return end
        local ok, res = CMD.fetchOwnerPos(S.devices[sid].owner, lang)
        if ok and type(res) == "table" then
            NET.send(sid, {
                type = "wp_pos", ok = true,
                x = res.x, y = res.y, z = res.z,
                dimId = res.dimId, dimKey = res.dimKey, dimName = res.dimName
            })
        else
            NET.send(sid, { type = "wp_pos", ok = false, msg = tostring(res or U.tr(lang, "err_cmd")) })
        end
        return
    end

    if t == "wp_tp" then
        if not NET.hasApp(sid, "waypoints") then NET.send(sid, { type = "wp_tp_res", ok = false, msg = U.tr(lang, "err_disabled") }) return end
        local ok, resMsg = CMD.runWaypointTp(S.devices[sid].owner, msg.dimId, msg.x, msg.y, msg.z, msg.name, lang)
        NET.send(sid, { type = "wp_tp_res", ok = ok, msg = resMsg })
        return
    end

    if t == "sms_peers" then
        if not NET.hasApp(sid, "sms") then return end
        local peers = {}
        for id, d in pairs(S.devices) do
            if type(d) == "table" and d.status == "active" and (d.isMaster or (d.apps and d.apps.sms == true)) then
                table.insert(peers, { id = tonumber(id) or id, owner = d.owner or "" })
            end
        end
        table.sort(peers, function(a, b) return (tonumber(a.id) or 0) < (tonumber(b.id) or 0) end)
        NET.send(sid, { type = "sms_peers_res", peers = peers })
        return
    end

    if t == "sms_pull" then
        if not NET.hasApp(sid, "sms") then return end
        NET.flushSmsQueue(sid)
        return
    end

    if t == "sms_ack" then
        local key = tostring(sid)
        local q = S.smsQueue[key]
        if type(q) == "table" and msg.msgId then
            for i = #q, 1, -1 do
                if q[i].msgId == msg.msgId then table.remove(q, i) end
            end
            if #q == 0 then S.smsQueue[key] = nil end
            U.saveSmsQueue()
        end
        return
    end

    if t == "sms_send" then
        if not NET.hasApp(sid, "sms") then
            NET.send(sid, { type = "sms_send_res", ok = false, msg = U.tr(lang, "err_disabled") })
            return
        end
        local tid = tonumber(msg.to)
        local text = tostring(msg.text or ""):sub(1, 200)
        if not tid or text == "" then
            NET.send(sid, { type = "sms_send_res", ok = false, msg = U.tr(lang, "err_invalid") })
            return
        end
        local td = S.devices[tid]
        if not td or td.status ~= "active" then
            NET.send(sid, { type = "sms_send_res", ok = false, msg = U.tr(lang, "err_sms_target", tid) })
            return
        end
        if not (td.isMaster or (td.apps and td.apps.sms == true)) then
            NET.send(sid, { type = "sms_send_res", ok = false, msg = U.tr(lang, "err_sms_perm", tid) })
            return
        end
        local senderOwner = (S.devices[sid] and S.devices[sid].owner) or ""
        local rxPkt = {
            type = "sms_rx",
            from = sid,
            fromOwner = senderOwner,
            text = text,
            msgId = tostring(msg.msgId or (tostring(sid) .. "_" .. tostring(os.epoch("utc")))),
            ts = tonumber(msg.ts) or math.floor(U.now())
        }
        local qKey = tostring(tid)
        S.smsQueue[qKey] = S.smsQueue[qKey] or {}
        table.insert(S.smsQueue[qKey], rxPkt)
        while #S.smsQueue[qKey] > 40 do table.remove(S.smsQueue[qKey], 1) end
        U.saveSmsQueue()

        NET.send(tid, rxPkt)
        NET.send(sid, { type = "sms_send_res", ok = true, msgId = rxPkt.msgId })
        if td.owner then
            CMD.sendSmsChatNotify(td.owner, sid, senderOwner, text, U.normLang(td.lang))
        end
        return
    end

    if t == "sms_copy_chat" then
        local d = S.devices[sid]
        if d and d.owner and type(msg.text) == "string" and msg.text ~= "" then
            CMD.sendCopyChat(d.owner, msg.text, lang)
        end
        return
    end

    if t == "fc_notify_self" then
        local d = S.devices[sid]
        if d and d.owner then
            local m = (msg.kind == "request") and "request" or ((msg.isInvite == true) and "invite" or "msg")
            CMD.sendFcChatNotify(d.owner, msg.from, msg.text, m, lang)
        end
        return
    end

    if t == "fc_invite_peer" then
        local tu = string.lower(tostring(msg.targetUser or ""))
        local te = string.lower(tostring(msg.targetEmail or ""))
        local fromU = tostring(msg.fromUser or (S.devices[sid] and S.devices[sid].owner) or "?")
        if tu == "" and te == "" then return end
        local notifiedOwners = {}
        for _, td in pairs(S.devices) do
            if type(td) == "table" and td.status == "active" and td.owner then
                local cu = string.lower(tostring(td.cloudUser or ""))
                local ce = string.lower(tostring(td.cloudEmail or ""))
                local ow = string.lower(tostring(td.owner or ""))
                local hit = (tu ~= "" and (cu == tu or ow == tu)) or (te ~= "" and ce == te)
                if hit and not notifiedOwners[ow] then
                    notifiedOwners[ow] = true
                    CMD.sendFcChatNotify(td.owner, fromU, "", (msg.isRequest == true) and "request" or "invite", U.normLang(td.lang))
                end
            end
        end
        return
    end
end

-- ================= [主循环协程 + 云端复核] =================

local function waitOrWake(sec)
    local t = os.startTimer(sec)
    while true do
        local ev, p1 = os.pullEvent()
        if (ev == "timer" and p1 == t) or ev == "wake_poll" or ev == "node_revoked" then
            if ev ~= "timer" then os.cancelTimer(t) end
            return
        elseif ev == "peripheral" then U.ensureModemOpen() end
    end
end

-- 快速通道消息表：永不调用 CMD.exec，在 rxLoop 中 <1ms 立即响应，彻底消除心跳/探测丢包
local FAST_TYPES = {
    probe = true, hb = true, mode = true, select = true,
    set_lang = true, sms_ack = true
}

local function rxLoop()
    while not S.revokedReason do
        U.ensureModemOpen()
        local sid, msg = rednet.receive(C.PROTOCOL, 2)
        if sid and type(msg) == "table" and type(msg.type) == "string" then
            S.rxCount = S.rxCount + 1
            if FAST_TYPES[msg.type] then
                local ok, err = pcall(NET.handleMessage, sid, msg)
                if not ok then S.lastErr = tostring(err) end
            else
                if #S.cmdQueue < 64 then
                    table.insert(S.cmdQueue, { sid = sid, msg = msg })
                    os.queueEvent("cmd_q")
                end
            end
        end
    end
end

local function cmdWorkerLoop()
    while not S.revokedReason do
        if #S.cmdQueue == 0 then
            local t = os.startTimer(2)
            while #S.cmdQueue == 0 and not S.revokedReason do
                local ev, p1 = os.pullEvent()
                if ev == "cmd_q" or ev == "node_revoked" or (ev == "timer" and p1 == t) then
                    if ev ~= "timer" then os.cancelTimer(t) end
                    break
                end
            end
        end
        while #S.cmdQueue > 0 and not S.revokedReason do
            local job = table.remove(S.cmdQueue, 1)
            if job then
                local ok, err = pcall(NET.handleMessage, job.sid, job.msg)
                if not ok then S.lastErr = tostring(err) end
            end
        end
    end
end

local function cloudHeartbeatLoop()
    while not S.revokedReason do
        local waitSec = (S.cloudStatus == "OK") and C.CLOUD_HB_INT or C.CLOUD_RETRY_INT
        sleep(waitSec)
        local alive, reason = CLOUD.heartbeat()
        if not alive then
            for id in pairs(S.sessions) do
                NET.send(id, { type = "node_revoked", reason = reason or "Revoked" })
            end
            os.queueEvent("node_revoked")
            return
        end
    end
end

local function pollLoop()
    while not S.revokedReason do
        U.ensureModemOpen()
        local now = U.now()
        if now < S.reloadUntil then
            term.setCursorPos(1, 7) term.setTextColor(colors.yellow) term.clearLine()
            term.write(string.format("Reloading pause: %.1fs", S.reloadUntil - now))
            sleep(0.5)
        else
            local subs = { desktop = {}, list = {}, world = {}, rules = {}, datapack = {}, devices = {}, detail = {} }
            local activeCount, hasDetail = 0, false

            for id, sess in pairs(S.sessions) do
                if (now - sess.lastSeen) > C.SESSION_TTL or not NET.hasApp(id, "any") then
                    S.sessions[id] = nil
                else
                    activeCount = activeCount + 1
                    if sess.mode == "detail" and sess.target then
                        hasDetail = true
                        subs.detail[sess.target] = subs.detail[sess.target] or {}
                        table.insert(subs.detail[sess.target], id)
                    elseif subs[sess.mode] then
                        table.insert(subs[sess.mode], id)
                    end
                end
            end

            local okRun, err = pcall(function()
                if hasDetail then
                    for tName, ids in pairs(subs.detail) do
                        local pkt = CMD.collectPlayerPacket(tName)
                        for _, id in ipairs(ids) do NET.send(id, pkt) end
                    end
                end
                if #subs.desktop > 0 and (now - S.lastPoll.desktop) >= C.DESKTOP_INT then
                    S.lastPoll.desktop = now
                    local pkt = CMD.fetchDesktopInfo()
                    for _, id in ipairs(subs.desktop) do NET.send(id, pkt) end
                end
                if #subs.list > 0 and (now - S.lastPoll.list) >= C.LIST_INT then
                    S.lastPoll.list = now
                    local pkt = { type = "list", players = CMD.fetchOnlinePlayers() }
                    for _, id in ipairs(subs.list) do NET.send(id, pkt) end
                end
                if #subs.world > 0 and (now - S.lastPoll.world) >= C.WORLD_INT then
                    S.lastPoll.world = now
                    local pkt = CMD.fetchWorldInfo()
                    for _, id in ipairs(subs.world) do NET.send(id, pkt) end
                end
                if #subs.rules > 0 and (now - S.lastPoll.rules) >= C.RULES_INT then
                    S.lastPoll.rules = now
                    local pkt = CMD.fetchGamerules()
                    for _, id in ipairs(subs.rules) do NET.send(id, pkt) end
                end
                if #subs.datapack > 0 and (now - S.lastPoll.datapack) >= C.DP_INT then
                    S.lastPoll.datapack = now
                    local pkt = CMD.fetchDatapacks()
                    for _, id in ipairs(subs.datapack) do NET.send(id, pkt) end
                end
                if #subs.devices > 0 and (now - S.lastPoll.devices) >= C.LIST_INT then
                    S.lastPoll.devices = now
                    local pkt = { type = "devices", devices = U.buildDeviceList() }
                    for _, id in ipairs(subs.devices) do NET.send(id, pkt) end
                end
            end)
            if not okRun then S.lastErr = tostring(err) else S.lastErr = nil end

            term.setCursorPos(1, 1) term.setTextColor(colors.lime) term.clearLine()
            term.write("STEALTH OS NODE v11.1 [" .. tostring(S.cfg.serverName):sub(1, 16) .. "]")
            term.setCursorPos(1, 2) term.setTextColor(colors.cyan) term.clearLine()
            term.write("Node: " .. tostring(S.cfg.nodeId) .. " | Cloud: " .. tostring(S.cloudStatus))
            term.setCursorPos(1, 3) term.setTextColor(colors.white) term.clearLine()
            term.write(string.format("Act:%d Pend:%d Rx:%d Tx:%d Q:%d", activeCount, U.countPending(), S.rxCount, S.sentCount, #S.cmdQueue))
            term.setCursorPos(1, 4) term.setTextColor(colors.yellow) term.clearLine()
            term.write("Local Admin: " .. U.adminName() .. " (Cloud: " .. tostring(S.cfg.cloudUser or "?") .. ")")
            term.setCursorPos(1, 5) term.setTextColor(colors.lightGray) term.clearLine()
            term.write("OTP: " .. tostring(S.lastOtpLog):sub(1, 42))
            term.setCursorPos(1, 7) term.clearLine()
            if S.lastErr then
                term.setTextColor(colors.red)
                term.write("Err: " .. S.lastErr:sub(1, 42))
            end

            local targetWait = hasDetail and C.DETAIL_INT or (activeCount > 0 and 0.5 or 1.0)
            local remain = targetWait - (U.now() - now)
            waitOrWake(remain > 0.01 and remain or 0.05)
        end
    end
end

-- ================= [主启动流程] =================

U.ensureModemOpen()
if not U.loadCfg() then
    if not runActivationWizard() then return end
end

term.setBackgroundColor(colors.black)
term.clear()
term.setCursorPos(1, 1)
term.setTextColor(colors.cyan)
print("Verifying node with api.stealthos.tech...")
local alive, reason = CLOUD.heartbeat()
if not alive then
    term.setTextColor(colors.red)
    print("\nNODE REVOKED / SUSPENDED:")
    print(tostring(reason))
    term.setTextColor(colors.yellow)
    print("\nPress [R] to re-activate, or any key to exit.")
    local _, k = os.pullEvent("key")
    if k == keys.r then
        if fs.exists(C.CFG_FILE) then fs.delete(C.CFG_FILE) end
        os.reboot()
    end
    return
end

U.loadDevices()
CMD.initScoreboards()
term.setBackgroundColor(colors.black)
term.clear()
parallel.waitForAny(rxLoop, cmdWorkerLoop, pollLoop, cloudHeartbeatLoop)

if S.revokedReason then
    term.setBackgroundColor(colors.black)
    term.clear()
    term.setCursorPos(1, 1)
    term.setTextColor(colors.red)
    print("=== STEALTH OS NODE STOPPED ===")
    print("Reason: " .. tostring(S.revokedReason))
    term.setTextColor(colors.yellow)
    print("\nRun `rm server_cfg.dat` then `reboot` to reactivate.")
end
