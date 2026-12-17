-- ==========================================
-- Stealth OS v11.4.0 双通道网络模块
-- 通道 1：本地 rednet (stealth_mon_v10) + Pocket Unlimited 原生 Modem 兼容直连层
--         + v11.4.0 多调制器并行引擎 (openAllModems / broadcastProtoAll / sendProtoAll)，
--           支持有线网线集群 (4x3 影院/PPT 节点) 与无线末影调制器同时无冲突工作
-- 通道 2：公网 HTTP / Cloudflare Workers (api.stealthos.tech)
-- ==========================================

local CH_BROADCAST = 65535
local MAX_ID_CH    = 65500

local NET = {
    PROTOCOL = "stealth_mon_v10",
    serverId = nil,
    lastRx = 0,
    rxBeat = 0,
    rttMs = nil,
    missedHb = 0,
    hasModem = false,
    openModemCount = 0,
    modemDirty = true,
    rawMode = false,
    modem = nil,
    modemName = nil,
    langProvider = function() return "zh_cn" end
}

local msgSeq = math.random(0, 9999)
local bootSalt = (os.getComputerID() * 37) % 1000
local seenIds = {}
local seenOrder = {}

local function now()
    return os.epoch("utc") / 1000
end

local function myChannel()
    return os.getComputerID() % MAX_ID_CH
end

local function nextMsgId()
    msgSeq = (msgSeq + 1) % 10000
    return ((os.epoch("utc") % 100000) * 10000) + ((msgSeq + bootSalt) % 10000)
end

local function isDupMsgId(id)
    if id == nil then return false end
    if seenIds[id] then return true end
    seenIds[id] = true
    table.insert(seenOrder, id)
    if #seenOrder > 64 then
        local old = table.remove(seenOrder, 1)
        seenIds[old] = nil
    end
    return false
end

local function findWirelessModem()
    local m = peripheral.find("modem", function(_, dev)
        return type(dev.isWireless) == "function" and dev.isWireless()
    end)
    if m then return m, peripheral.getName(m) end

    for _, name in ipairs(peripheral.getNames()) do
        local hasM = (peripheral.hasType and peripheral.hasType(name, "modem")) or (peripheral.getType(name) == "modem")
        if hasM then
            local dev = peripheral.wrap(name)
            if dev and type(dev.transmit) == "function" and type(dev.open) == "function" then
                if (type(dev.isWireless) ~= "function") or dev.isWireless() then
                    return dev, name
                end
            end
        end
    end
    return nil, nil
end

function NET.invalidateModem()
    NET.modemDirty = true
end

local LOCAL_MODEM_SIDES = { "top", "bottom", "left", "right", "front", "back" }

function NET.openAllModems()
    local cnt = 0
    local seen = {}
    local function tryOpenSide(name)
        if seen[name] or not peripheral.isPresent(name) then return end
        local isM = (peripheral.hasType and peripheral.hasType(name, "modem")) or (peripheral.getType(name) == "modem")
        if not isM then return end
        seen[name] = true
        if not rednet.isOpen(name) then pcall(rednet.open, name) end
        if rednet.isOpen(name) then cnt = cnt + 1 end
    end
    for _, side in ipairs(LOCAL_MODEM_SIDES) do tryOpenSide(side) end
    for _, name in ipairs(peripheral.getNames()) do tryOpenSide(name) end
    local wOk = NET.ensureModem()
    NET.openModemCount = cnt
    return (cnt > 0) or wOk
end

function NET.ensureModem(forceRescan)
    if (not forceRescan) and (not NET.modemDirty) and NET.hasModem and NET.modem and NET.modemName then
        if NET.rawMode then
            local ch = myChannel()
            if type(NET.modem.isOpen) == "function" then
                local ok1, o1 = pcall(NET.modem.isOpen, ch)
                local ok2, o2 = pcall(NET.modem.isOpen, CH_BROADCAST)
                if ok1 and ok2 then
                    if not o1 then pcall(NET.modem.open, ch) end
                    if not o2 then pcall(NET.modem.open, CH_BROADCAST) end
                    return true
                end
            else
                return true
            end
        elseif rednet.isOpen(NET.modemName) then
            return true
        end
    end

    NET.modemDirty = false
    local m, nm = findWirelessModem()
    if not m or not nm then
        NET.hasModem = false
        NET.rawMode = false
        NET.modem = nil
        NET.modemName = nil
        return false
    end

    NET.modem = m
    NET.modemName = nm
    NET.hasModem = true

    if rednet.isOpen(nm) then
        NET.rawMode = false
        return true
    end
    local ok = pcall(rednet.open, nm)
    if ok and rednet.isOpen(nm) then
        NET.rawMode = false
        return true
    end

    NET.rawMode = true
    local ch = myChannel()
    if type(m.isOpen) ~= "function" or not m.isOpen(ch) then pcall(m.open, ch) end
    if type(m.isOpen) ~= "function" or not m.isOpen(CH_BROADCAST) then pcall(m.open, CH_BROADCAST) end
    return true
end

local function rawTransmitProto(targetId, proto, msg)
    if not NET.modem or type(NET.modem.transmit) ~= "function" then return false end
    local ch = targetId and (targetId % MAX_ID_CH) or CH_BROADCAST
    local recip = targetId or CH_BROADCAST
    local envelope = {
        nMessageID = nextMsgId(),
        nRecipient = recip,
        message = msg,
        sProtocol = proto or NET.PROTOCOL
    }
    pcall(NET.modem.transmit, ch, myChannel(), envelope)
    return true
end

local function rawTransmit(targetId, msg)
    return rawTransmitProto(targetId, NET.PROTOCOL, msg)
end

function NET.broadcastProto(proto, msg)
    if not NET.ensureModem() then return false end
    if NET.rawMode then
        return rawTransmitProto(nil, proto, msg)
    end
    pcall(rednet.broadcast, msg, proto)
    return true
end

function NET.sendProto(targetId, proto, msg)
    if not NET.ensureModem() then return false end
    if NET.rawMode then
        return rawTransmitProto(targetId, proto, msg)
    end
    pcall(rednet.send, targetId, msg, proto)
    return true
end

-- 同时覆盖有线 + 无线调制器（专供 4x3 影院与集群 PPT 节点控制）
function NET.broadcastProtoAll(proto, msg)
    if not NET.openAllModems() then return false end
    pcall(rednet.broadcast, msg, proto)
    if NET.rawMode then
        rawTransmitProto(nil, proto, msg)
    end
    return true
end

function NET.sendProtoAll(targetId, proto, msg)
    if not NET.openAllModems() then return false end
    pcall(rednet.send, targetId, msg, proto)
    if NET.rawMode then
        rawTransmitProto(targetId, proto, msg)
    end
    return true
end

function NET.send(msg)
    if not NET.ensureModem() then return false end
    msg.lang = NET.langProvider()
    if NET.rawMode then
        return rawTransmit(NET.serverId, msg)
    end
    if NET.serverId then
        pcall(rednet.send, NET.serverId, msg, NET.PROTOCOL)
    else
        pcall(rednet.broadcast, msg, NET.PROTOCOL)
    end
    return true
end

function NET.probe()
    if not NET.ensureModem() then return false end
    local pkt = { type = "probe", lang = NET.langProvider() }
    if NET.rawMode then
        return rawTransmit(nil, pkt)
    end
    pcall(rednet.broadcast, pkt, NET.PROTOCOL)
    return true
end

function NET.unwrapProtoMessage(side, ch, replyCh, raw)
    if not NET.rawMode then return nil, nil, nil end
    if NET.modemName and side ~= NET.modemName then return nil, nil, nil end
    if ch ~= myChannel() and ch ~= CH_BROADCAST then return nil, nil, nil end
    if type(raw) ~= "table" then return nil, nil, nil end
    if type(raw.sProtocol) ~= "string" then return nil, nil, nil end
    if type(raw.message) ~= "table" then return nil, nil, nil end
    local myId = os.getComputerID()
    if raw.nRecipient ~= myId and raw.nRecipient ~= CH_BROADCAST then return nil, nil, nil end
    if isDupMsgId(raw.nMessageID) then return nil, nil, nil end
    return replyCh, raw.message, raw.sProtocol
end

function NET.unwrapModemMessage(side, ch, replyCh, raw)
    local sid, pkt, proto = NET.unwrapProtoMessage(side, ch, replyCh, raw)
    if sid and proto == NET.PROTOCOL then return sid, pkt end
    return nil, nil
end

function NET.resetLocal()
    NET.serverId = nil
    NET.lastRx = 0
    NET.rttMs = nil
    NET.missedHb = 0
end

function NET.markRx(sid, rttMs)
    if sid then NET.serverId = sid end
    NET.lastRx = now()
    NET.missedHb = 0
    NET.rxBeat = (NET.rxBeat % 10) + 1
    if tonumber(rttMs) and tonumber(rttMs) >= 0 and tonumber(rttMs) < 10000 then
        local v = math.floor(tonumber(rttMs) + 0.5)
        NET.rttMs = NET.rttMs and math.floor(NET.rttMs * 0.5 + v * 0.5 + 0.5) or v
    end
end

function NET.sigInfo()
    local age = (NET.lastRx > 0) and (now() - NET.lastRx) or 999
    local sp = ({ "|", "/", "-", "\\" })[(NET.rxBeat % 4) + 1]
    if age < 4.5 then return true, sp, 3, NET.rttMs
    elseif age < 10.0 then return true, sp, 2, NET.rttMs
    elseif age < 15.0 then return true, sp, 1, NET.rttMs
    else return false, sp, 0, NET.rttMs end
end

function NET.broadcastLocal(msg)
    if not NET.ensureModem(true) then return false end
    msg.lang = NET.langProvider()
    if NET.rawMode then
        return rawTransmit(nil, msg)
    end
    pcall(rednet.broadcast, msg, NET.PROTOCOL)
    return true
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

local function jsonEscapeAscii(str)
    str = tostring(str or "")
    local out = {}
    local i = 1
    while true do
        local b = str:byte(i)
        if not b then break end
        if b < 0 then b = b + 256 end
        if b > 255 then
            if b <= 0xFFFF then
                table.insert(out, string.format("\\u%04x", b))
            else
                local u = b - 0x10000
                table.insert(out, string.format("\\u%04x\\u%04x", 0xD800 + math.floor(u / 1024), 0xDC00 + (u % 1024)))
            end
            i = i + 1
        elseif b < 128 then
            if b == 34 then table.insert(out, '\\"')
            elseif b == 92 then table.insert(out, "\\\\")
            elseif b == 10 then table.insert(out, "\\n")
            elseif b == 13 then table.insert(out, "\\r")
            elseif b == 9 then table.insert(out, "\\t")
            elseif b < 32 then table.insert(out, string.format("\\u%04x", b))
            else table.insert(out, string.char(b)) end
            i = i + 1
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
        end
    end
    return '"' .. table.concat(out) .. '"'
end

local function serializeJsonAscii(val, depth)
    depth = (depth or 0) + 1
    if depth > 16 then return "null" end
    local tp = type(val)
    if tp == "nil" then return "null"
    elseif tp == "boolean" then return val and "true" or "false"
    elseif tp == "number" then
        if val ~= val or val == math.huge or val == -math.huge then return "0" end
        return tostring(val)
    elseif tp == "string" then
        return jsonEscapeAscii(val)
    elseif tp == "table" then
        local maxIdx, cnt = 0, 0
        local isArr = true
        for k in pairs(val) do
            cnt = cnt + 1
            if type(k) == "number" and k >= 1 and math.floor(k) == k then
                if k > maxIdx then maxIdx = k end
            else
                isArr = false
            end
        end
        if cnt == 0 then return "{}" end
        if isArr and maxIdx == cnt then
            local parts = {}
            for i = 1, cnt do parts[i] = serializeJsonAscii(val[i], depth) end
            return "[" .. table.concat(parts, ",") .. "]"
        else
            local parts = {}
            for k, v in pairs(val) do
                if type(k) == "string" or type(k) == "number" then
                    table.insert(parts, jsonEscapeAscii(tostring(k)) .. ":" .. serializeJsonAscii(v, depth))
                end
            end
            return "{" .. table.concat(parts, ",") .. "}"
        end
    end
    return "null"
end

function NET.toJsonAscii(val)
    return serializeJsonAscii(val, 0)
end

function NET.httpRequestAsync(url, payload, headers)
    if not NET.httpEnabled() or type(http.request) ~= "function" then
        return false, "HTTP disabled"
    end
    local hdrs = {}
    if type(headers) == "table" then
        for k, v in pairs(headers) do hdrs[k] = v end
    end
    local bodyStr = nil
    if payload ~= nil then
        hdrs["Content-Type"] = "application/json; charset=utf-8"
        bodyStr = (type(payload) == "string") and payload or NET.toJsonAscii(payload)
    end
    local ok, err = pcall(http.request, url, bodyStr, hdrs)
    if not ok then return false, tostring(err) end
    return true, nil
end

function NET.httpPostJson(url, payload, headers)
    if not NET.httpEnabled() then return false, 0, "HTTP disabled", 0 end
    local hdrs = {}
    if type(headers) == "table" then
        for k, v in pairs(headers) do hdrs[k] = v end
    end
    hdrs["Content-Type"] = "application/json; charset=utf-8"
    local bodyStr = NET.toJsonAscii(payload or {})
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
