-- ==========================================
-- Stealth OS v10.0 SNBT 与旅行者背包解析模块
-- ==========================================

local NBT = {}

function NBT.idName(id)
    local s = tostring(id or ""):match(":(.+)$") or tostring(id or "")
    s = s:gsub("_", " ")
    s = s:gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b end)
    return s
end

function NBT.isBackpack(id)
    if type(id) ~= "string" then return false end
    local lid = string.lower(id)
    if not lid:find("^travelersbackpack:") then return false end
    local p = lid:match("^travelersbackpack:(.+)$") or ""
    if p == "" or p:find("upgrade") or p:find("hose") or p:find("tank")
       or p:find("sleeping_bag") or p:find("nozzle") then return false end
    return true
end

function NBT.itemName(id)
    local base = NBT.idName(id)
    if NBT.isBackpack(id) and not string.lower(base):find("backpack") then
        return base .. " Backpack"
    end
    return base
end

function NBT.roman(n)
    local m = { "I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX", "X" }
    return m[n] or tostring(n)
end

function NBT.parseSNBT(str)
    if type(str) ~= "string" then return nil end
    local pos, len = 1, #str
    local function skip() while pos <= len and str:sub(pos, pos):match("%s") do pos = pos + 1 end end
    local parseVal
    local function parseStr()
        local q = str:sub(pos, pos) pos = pos + 1
        local out = {}
        while pos <= len do
            local ch = str:sub(pos, pos)
            if ch == "\\" and pos < len then table.insert(out, str:sub(pos + 1, pos + 1)) pos = pos + 2
            elseif ch == q then pos = pos + 1 return table.concat(out)
            else table.insert(out, ch) pos = pos + 1 end
        end
        return table.concat(out)
    end
    local function parseComp()
        local obj = {} pos = pos + 1 skip()
        if pos <= len and str:sub(pos, pos) == "}" then pos = pos + 1 return obj end
        while pos <= len do
            skip()
            local bef, ch = pos, str:sub(pos, pos)
            if ch == "}" then pos = pos + 1 break end
            local k
            if ch == '"' or ch == "'" then k = parseStr()
            else
                local s = pos
                while pos <= len and str:sub(pos, pos):match("[%w_%-%.%+]") do pos = pos + 1 end
                k = str:sub(s, pos - 1)
            end
            if not k or k == "" then break end
            skip() if str:sub(pos, pos) == ":" then pos = pos + 1 end
            obj[k] = parseVal()
            skip()
            local sep = str:sub(pos, pos)
            if sep == "," then pos = pos + 1 elseif sep == "}" then pos = pos + 1 break elseif pos == bef then break end
        end
        return obj
    end
    local function parseList()
        local arr = {} pos = pos + 1 skip()
        if pos + 1 <= len and str:sub(pos, pos):match("[IBL]") and str:sub(pos + 1, pos + 1) == ";" then pos = pos + 2 skip() end
        if pos <= len and str:sub(pos, pos) == "]" then pos = pos + 1 return arr end
        while pos <= len do
            skip()
            local bef = pos
            if str:sub(pos, pos) == "]" then pos = pos + 1 break end
            table.insert(arr, parseVal())
            skip()
            local sep = str:sub(pos, pos)
            if sep == "," then pos = pos + 1 elseif sep == "]" then pos = pos + 1 break elseif pos == bef then break end
        end
        return arr
    end
    parseVal = function()
        skip() if pos > len then return nil end
        local ch = str:sub(pos, pos)
        if ch == "{" then return parseComp()
        elseif ch == "[" then return parseList()
        elseif ch == '"' or ch == "'" then return parseStr()
        else
            local s = pos
            while pos <= len and not str:sub(pos, pos):match("[%s,%}%]]") do pos = pos + 1 end
            if pos == s then pos = pos + 1 return nil end
            local tok = str:sub(s, pos - 1)
            if tok == "true" then return true elseif tok == "false" then return false end
            local num = tonumber(tok:match("^([%-%+%d%.eE]+)[bBsSlLfFdD]?$"))
            return (num ~= nil) and num or tok
        end
    end
    return parseVal()
end

function NBT.jsonText(raw)
    if type(raw) ~= "string" then return tostring(raw or "") end
    local ok, parsed = pcall(NBT.parseSNBT, raw)
    if not ok or parsed == nil then return raw end
    local function col(n, out)
        if type(n) == "string" then table.insert(out, n)
        elseif type(n) == "table" then
            if type(n.text) == "string" then table.insert(out, n.text) end
            if type(n.translate) == "string" then table.insert(out, n.translate) end
            if type(n.extra) == "table" then for _, c in ipairs(n.extra) do col(c, out) end end
            for i = 1, #n do col(n[i], out) end
        end
    end
    local o = {} col(parsed, o)
    local r = table.concat(o)
    return r ~= "" and r or raw
end

function NBT.strVal(v, d)
    d = d or 0
    if type(v) == "table" then
        if d >= 2 then return "{..}" end
        local p = {}
        if #v > 0 then
            for i = 1, math.min(#v, 3) do table.insert(p, NBT.strVal(v[i], d + 1)) end
            if #v > 3 then table.insert(p, "..") end
            return "[" .. table.concat(p, ",") .. "]"
        else
            local ks = {} for k in pairs(v) do table.insert(ks, k) end table.sort(ks)
            for i = 1, math.min(#ks, 3) do table.insert(p, ks[i]:gsub("^minecraft:", "") .. "=" .. NBT.strVal(v[ks[i]], d + 1)) end
            if #ks > 3 then table.insert(p, "..") end
            return "{" .. table.concat(p, ",") .. "}"
        end
    end
    return tostring(v)
end

function NBT.tank(t)
    if type(t) ~= "table" then return "-" end
    local fid = t.id or t.FluidName or t.fluid
    local amt = tonumber(t.amount or t.Amount) or 0
    if not fid or amt <= 0 or fid == "minecraft:empty" then return "-" end
    return string.format("%s %d", NBT.idName(fid):sub(1, 6), amt)
end

function NBT.parseBackpack(entry, cache)
    if not entry then return nil end
    if cache and cache.raw == entry.raw and cache.parsed then return cache.parsed end
    local bp = {
        id = entry.id, name = entry.name, slot = entry.slot,
        tier = nil, storageSlots = nil, storageUsed = 0,
        leftTank = "-", rightTank = "-", items = {}, byKey = {}
    }
    local ok, nbt = pcall(NBT.parseSNBT, entry.raw)
    if not ok or type(nbt) ~= "table" then
        if cache then cache.raw, cache.parsed = entry.raw, bp end
        return bp
    end
    local comps = type(nbt.components) == "table" and nbt.components or {}
    bp.tier = tonumber(comps["travelersbackpack:tier"])
    bp.storageSlots = tonumber(comps["travelersbackpack:storage_slots"])
    local ri = comps["travelersbackpack:render_info"]
    local tr = type(ri) == "table" and (ri.RenderInfo or ri) or comps["travelersbackpack:tanks"]
    if type(tr) == "table" then
        bp.leftTank = NBT.tank(tr.LeftTank or tr.left_tank)
        bp.rightTank = NBT.tank(tr.RightTank or tr.right_tank)
    end
    local function grab(list, pre, col, isSt)
        if type(list) ~= "table" then return end
        local tmp = {}
        for idx, elem in ipairs(list) do
            if type(elem) == "table" then
                local sn = tonumber(elem.slot or elem.Slot) or (idx - 1)
                local io = type(elem.item) == "table" and elem.item or (elem.id and elem)
                if type(io) == "table" and io.id and io.id ~= "minecraft:air" then
                    local tag = (pre == "S") and string.format("S%02d", sn + 1) or (pre .. (sn + 1))
                    local key = pre .. sn
                    table.insert(tmp, {
                        key = key, sortSlot = sn, tag = tag, id = io.id,
                        name = NBT.itemName(io.id), count = tonumber(io.count or io.Count) or 1,
                        color = NBT.isBackpack(io.id) and colors.cyan or col, nbt = io
                    })
                end
            end
        end
        table.sort(tmp, function(a, b) return a.sortSlot < b.sortSlot end)
        if isSt then bp.storageUsed = #tmp end
        for _, it in ipairs(tmp) do table.insert(bp.items, it) bp.byKey[it.key] = it end
    end
    grab(comps["travelersbackpack:backpack_container"], "S", colors.white, true)
    grab(comps["travelersbackpack:tools_container"], "T", colors.yellow, false)
    grab(comps["travelersbackpack:upgrades"] or comps["travelersbackpack:upgrades_container"], "U", colors.magenta, false)
    if cache then cache.raw, cache.parsed = entry.raw, bp end
    return bp
end

function NBT.detailLines(entry, maxW, isBpMeta, ui, tr)
    local lines = {}
    if not entry then table.insert(lines, { text = tr("p_slot_empty"), color = colors.gray }) return lines end
    ui.pushWrapped(lines, "", entry.name, colors.yellow, maxW)
    ui.pushWrapped(lines, "ID:", entry.id, colors.lightGray, maxW)
    ui.pushWrapped(lines, tr("dt_qty"), "x" .. tostring(entry.count or 1), colors.white, maxW)
    local nbt = entry.nbt
    if not nbt and entry.raw then
        local ok, p = pcall(NBT.parseSNBT, entry.raw)
        if ok and type(p) == "table" then nbt = p end
    end
    local comps = type(nbt) == "table" and nbt.components or nil
    if type(comps) ~= "table" or next(comps) == nil then
        table.insert(lines, { text = tr("p_no_comp"), color = colors.gray })
        return lines
    end
    local h = {}
    if comps["minecraft:custom_name"] then h["minecraft:custom_name"] = true ui.pushWrapped(lines, tr("dt_name"), NBT.jsonText(comps["minecraft:custom_name"]), colors.cyan, maxW) end
    local dmg, md, unb = comps["minecraft:damage"], comps["minecraft:max_damage"], comps["minecraft:unbreakable"]
    if dmg or md or unb then
        h["minecraft:damage"], h["minecraft:max_damage"], h["minecraft:unbreakable"] = true, true, true
        if unb then ui.pushWrapped(lines, tr("dt_dur"), tr("dt_unbrk"), colors.lime, maxW)
        elseif md and dmg then ui.pushWrapped(lines, tr("dt_dur"), string.format("%d/%d", math.max(0, md - dmg), md), colors.lime, maxW)
        elseif dmg then ui.pushWrapped(lines, tr("dt_dmg"), "-" .. dmg, colors.orange, maxW) end
    end
    for _, ek in ipairs({ "minecraft:enchantments", "minecraft:stored_enchantments" }) do
        if type(comps[ek]) == "table" then
            h[ek] = true
            local lvls = type(comps[ek].levels) == "table" and comps[ek].levels or comps[ek]
            local lst = {}
            for k, v in pairs(lvls) do if type(v) == "number" then table.insert(lst, NBT.idName(k) .. " " .. NBT.roman(v)) end end
            table.sort(lst)
            if #lst > 0 then ui.pushWrapped(lines, tr("dt_enc"), table.concat(lst, ", "), colors.magenta, maxW) end
        end
    end
    if type(comps["minecraft:lore"]) == "table" then
        h["minecraft:lore"] = true
        for _, l in ipairs(comps["minecraft:lore"]) do ui.pushWrapped(lines, ">", NBT.jsonText(l), colors.lightGray, maxW) end
    end
    if isBpMeta then
        h["travelersbackpack:backpack_container"], h["travelersbackpack:tools_container"], h["travelersbackpack:render_info"] = true, true, true
    end
    local ks = {}
    for k in pairs(comps) do if not h[k] then table.insert(ks, k) end end
    table.sort(ks)
    for _, k in ipairs(ks) do ui.pushWrapped(lines, k:gsub("^minecraft:", "") .. ":", NBT.strVal(comps[k], 0), colors.lightGray, maxW) end
    return lines
end

return NBT
