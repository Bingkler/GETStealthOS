-- ==========================================
-- Stealth OS v10.12.0 双通道网络模块
-- 通道 1：本地 rednet (stealth_mon_v10) + Pocket Unlimited 原生 Modem 兼容直连层
--         自动绕过 CC: Tweaked rednet.open 对 multi_pocket_upgrade 的主类型限制，
--         与服务端 rednet 协议 100% 线级兼容，地下命令电脑无需任何改动
-- 通道 2：公网 HTTP / Cloudflare Workers (api.stealthos.tech)
-- ==========================================

local CH_BROADCAST = 65535
local MAX_ID_CH    = 65500

local NET = {
    PROTOCOL = "stealth_mon_v10",
    serverId = nil,
    lastRx = 0,
    rxBeat = 0,
    hasModem = false,
    rawMode = false,
    modem = nil,
    modemName = nil,
    langProvider = function() return "zh_cn" end
}

local msgSeq = 0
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
    return ((os.epoch("utc") % 200000) * 10000) + msgSeq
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

function NET.ensureModem()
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

    -- 标准单外设调制器优先走原生 rednet.open
    if rednet.isOpen(nm) then
        NET.rawMode = false
        return true
    end
    local ok = pcall(rednet.open, nm)
    if ok and rednet.isOpen(nm) then
        NET.rawMode = false
        return true
    end

    -- Pocket Unlimited (multi_pocket_upgrade) 兼容模式：直接开启底层 Rednet 频段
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

-- 通用点对点无线广播/直发（兼容标准调制器与 Pocket Unlimited，供【本地闪传】等应用免服务端使用）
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

-- 解析 Pocket Unlimited 模式下的任意底层 Rednet 协议包（返回 senderId, payload, proto）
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
