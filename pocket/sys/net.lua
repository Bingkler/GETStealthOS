-- ==========================================
-- Stealth OS v10.0 双通道网络模块
-- 通道 1：本地 rednet (协议 stealth_mon_v10，支持节点发现 probe)
-- 通道 2：公网 HTTP / Cloudflare Workers (api.stealthos.tech)
-- ==========================================

local NET = {
    PROTOCOL = "stealth_mon_v10",
    serverId = nil,
    lastRx = 0,
    rxBeat = 0,
    hasModem = false,
    langProvider = function() return "zh_cn" end
}

local function now()
    return os.epoch("utc") / 1000
end

function NET.ensureModem()
    local m = peripheral.find("modem", function(_, dev) return dev.isWireless() end)
    if m then
        local nm = peripheral.getName(m)
        if not rednet.isOpen(nm) then pcall(rednet.open, nm) end
        NET.hasModem = true
        return true
    end
    NET.hasModem = false
    return false
end

function NET.send(msg)
    if not NET.ensureModem() then return false end
    msg.lang = NET.langProvider()
    if NET.serverId then
        pcall(rednet.send, NET.serverId, msg, NET.PROTOCOL)
    else
        pcall(rednet.broadcast, msg, NET.PROTOCOL)
    end
    return true
end

function NET.probe()
    if not NET.ensureModem() then return false end
    pcall(rednet.broadcast, { type = "probe", lang = NET.langProvider() }, NET.PROTOCOL)
    return true
end

function NET.resetLocal()
    NET.serverId = nil
    NET.lastRx = 0
end

function NET.markRx(sid)
    NET.serverId = sid
    NET.lastRx = now()
    NET.rxBeat = (NET.rxBeat % 10) + 1
end

function NET.sigInfo()
    local ok = (NET.lastRx > 0) and ((now() - NET.lastRx) < 7.0)
    local sp = ({ "|", "/", "-", "\\" })[(NET.rxBeat % 4) + 1]
    return ok, sp
end

function NET.httpEnabled()
    return (http ~= nil) and (type(http.get) == "function")
end

function NET.cleanBaseUrl(url)
    url = tostring(url or ""):match("^%s*(.-)%s*$")
    if url == "" then return "" end
    if not url:find("^https?://") then url = "https://" .. url end
    url = url:gsub("/+$", "")
    return url
end

function NET.httpGet(url, headers)
    if not NET.httpEnabled() then return false, 0, "HTTP disabled", 0 end
    local t0 = os.epoch("utc")
    local ok, resp, err = pcall(http.get, url, headers)
    local ms = math.max(0, os.epoch("utc") - t0)
    if not ok then return false, 0, tostring(resp), ms end
    if not resp then return false, 0, tostring(err or "Request failed"), ms end
    local code = resp.getResponseCode and resp.getResponseCode() or 200
    local body = resp.readAll() or ""
    resp.close()
    if code >= 200 and code < 300 then return true, code, body, ms end
    return false, code, "HTTP " .. tostring(code), ms
end

function NET.httpGetJson(url, headers)
    local ok, code, body, ms = NET.httpGet(url, headers)
    if not ok then return false, code, body, ms end
    if not textutils.unserializeJSON then return false, code, "No JSON parser", ms end
    local jok, data = pcall(textutils.unserializeJSON, body)
    if not jok or type(data) ~= "table" then return false, code, "Bad JSON", ms end
    return true, code, data, ms
end

function NET.httpPostJson(url, payload, headers)
    if not NET.httpEnabled() then return false, 0, "HTTP disabled", 0 end
    local hdrs = {}
    if type(headers) == "table" then
        for k, v in pairs(headers) do hdrs[k] = v end
    end
    hdrs["Content-Type"] = "application/json"
    local bodyStr = textutils.serializeJSON(payload or {})
    local t0 = os.epoch("utc")
    local ok, resp, err = pcall(http.post, url, bodyStr, hdrs)
    local ms = math.max(0, os.epoch("utc") - t0)
    if not ok then return false, 0, tostring(resp), ms end
    if not resp then return false, 0, tostring(err or "POST failed"), ms end
    local code = resp.getResponseCode and resp.getResponseCode() or 200
    local raw = resp.readAll() or ""
    resp.close()
    local jok, data = pcall(textutils.unserializeJSON, raw)
    if code >= 200 and code < 300 then
        return true, code, (jok and data or raw), ms
    end
    local errMsg = (jok and type(data) == "table" and data.error) or ("HTTP " .. tostring(code))
    return false, code, errMsg, ms
end

return NET
