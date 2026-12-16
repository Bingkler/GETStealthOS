-- ==========================================
-- Stealth OS v11.0.0 系统音效引擎 (/sys/sfx.lua)
-- 特性：
--   1. 自动探测并缓存扬声器外设（原生兼容标准 Speaker 与 Pocket Unlimited 多外设）
--   2. 三档音量模式：normal (标准) / soft (轻柔) / off (静音)
--   3. 全非阻塞多音阶旋律队列（通过 os.startTimer 步进，零卡顿不阻塞 UI 与网络）
-- ==========================================

local SFX = {
    mode = "normal", -- "normal" | "soft" | "off"
    MODES = { "normal", "soft", "off" },
    speaker = nil,
    probed = false,
    queue = {},
    timerId = nil,
    lastToastAt = 0
}

local function findSpeaker()
    local spk = peripheral.find("speaker")
    if spk and type(spk.playNote) == "function" then return spk end
    for _, name in ipairs(peripheral.getNames()) do
        local hasS = (peripheral.hasType and peripheral.hasType(name, "speaker")) or (peripheral.getType(name) == "speaker")
        if hasS then
            local dev = peripheral.wrap(name)
            if dev and type(dev.playNote) == "function" then return dev end
        end
    end
    return nil
end

function SFX.invalidate()
    SFX.speaker = nil
    SFX.probed = false
end

function SFX.refresh()
    SFX.speaker = findSpeaker()
    SFX.probed = true
    return SFX.speaker ~= nil
end

function SFX.hasSpeaker()
    if SFX.speaker and type(SFX.speaker.playNote) == "function" then return true end
    if SFX.probed then return false end
    return SFX.refresh()
end

function SFX.setMode(m)
    if m == "normal" or m == "soft" or m == "off" then
        SFX.mode = m
    else
        SFX.mode = "normal"
    end
    if SFX.mode == "off" then SFX.stopQueue() end
end

function SFX.nextMode(cur)
    for i, m in ipairs(SFX.MODES) do
        if m == cur then return SFX.MODES[(i % #SFX.MODES) + 1] end
    end
    return "normal"
end

function SFX.gain()
    if SFX.mode == "off" then return 0
    elseif SFX.mode == "soft" then return 0.45
    else return 1.0 end
end

function SFX.stopQueue()
    SFX.queue = {}
    if SFX.timerId then
        pcall(os.cancelTimer, SFX.timerId)
        SFX.timerId = nil
    end
end

local function emitNote(inst, vol, pitch)
    local g = SFX.gain()
    if g <= 0 or not SFX.hasSpeaker() then return false end
    local v = math.max(0.05, math.min(1.0, (vol or 0.35) * g))
    local p = math.max(0, math.min(24, math.floor((pitch or 12) + 0.5)))
    local ok = pcall(SFX.speaker.playNote, inst or "hat", v, p)
    if not ok then SFX.invalidate() end
    return ok
end

local function startSeq(steps)
    if SFX.gain() <= 0 or not SFX.hasSpeaker() then return end
    SFX.stopQueue()
    if type(steps) ~= "table" or #steps == 0 then return end
    local first = steps[1]
    emitNote(first[1], first[2], first[3])
    if #steps > 1 then
        for i = 2, #steps do table.insert(SFX.queue, steps[i]) end
        local delay = (first[4] and first[4] > 0) and first[4] or 0.065
        SFX.timerId = os.startTimer(delay)
    end
end

function SFX.handleTimer(tid)
    if not tid or tid ~= SFX.timerId then return false end
    SFX.timerId = nil
    if #SFX.queue == 0 or SFX.gain() <= 0 then
        SFX.queue = {}
        return true
    end
    local step = table.remove(SFX.queue, 1)
    if step then
        emitNote(step[1], step[2], step[3])
        if #SFX.queue > 0 then
            local delay = (step[4] and step[4] > 0) and step[4] or 0.065
            SFX.timerId = os.startTimer(delay)
        end
    end
    return true
end

function SFX.play(kind, arg)
    if SFX.gain() <= 0 then return end
    if kind == "press_down" then
        emitNote("hat", 0.22, 19)
    elseif kind == "tap" or kind == "click" then
        emitNote("bit", 0.20, 16)
    elseif kind == "cancel" then
        emitNote("snare", 0.14, 4)
    elseif kind == "back" then
        emitNote("harp", 0.26, 9)
    elseif kind == "page" then
        emitNote("hat", 0.18, 22)
    elseif kind == "toggle_on" then
        emitNote("bit", 0.25, 19)
    elseif kind == "toggle_off" then
        emitNote("bit", 0.22, 11)
    elseif kind == "pin" then
        local d = tonumber(arg) or 0
        emitNote("pling", 0.32, 8 + (d % 10))
    elseif kind == "open" then
        startSeq({
            { "pling", 0.30, 12, 0.055 },
            { "pling", 0.34, 17, 0 }
        })
    elseif kind == "boot" then
        startSeq({
            { "pling", 0.32, 10, 0.085 },
            { "pling", 0.36, 14, 0.085 },
            { "chime", 0.46, 17, 0 }
        })
    elseif kind == "unlock" then
        startSeq({
            { "chime", 0.36, 14, 0.065 },
            { "chime", 0.44, 19, 0 }
        })
    elseif kind == "lock" then
        startSeq({
            { "iron_xylophone", 0.34, 14, 0.055 },
            { "iron_xylophone", 0.32, 8,  0 }
        })
    elseif kind == "ok" or kind == "success" then
        startSeq({
            { "bell", 0.32, 15, 0.065 },
            { "bell", 0.40, 20, 0 }
        })
    elseif kind == "error" or kind == "denied" then
        startSeq({
            { "bass", 0.44, 5, 0.075 },
            { "bass", 0.40, 3, 0 }
        })
    elseif kind == "theme" then
        startSeq({
            { "chime", 0.32, 12, 0.055 },
            { "chime", 0.36, 16, 0.055 },
            { "chime", 0.42, 21, 0 }
        })
    elseif kind == "notify" or kind == "toast" then
        local t = os.epoch("utc") / 1000
        if (t - SFX.lastToastAt) < 0.6 then return end
        SFX.lastToastAt = t
        startSeq({
            { "bell", 0.40, 18, 0.075 },
            { "bell", 0.34, 22, 0 }
        })
    elseif kind == "sms" then
        startSeq({
            { "pling", 0.44, 16, 0.075 },
            { "bell",  0.46, 21, 0 }
        })
    end
end

return SFX
