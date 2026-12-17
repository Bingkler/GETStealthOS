-- ==========================================
-- Stealth OS v10.5 动态应用管理器 (/apps/*.lua)
-- 支持开机自动扫描、权限校验、热重载、云端安装与卸载
-- ==========================================

local AM = {
    APPS_DIR = "/apps",
    byId = {},
    list = {},
    errors = {}
}

function AM.reloadAll(keepId)
    local kept = keepId and AM.byId[keepId] or nil
    AM.byId = {}
    AM.list = {}
    AM.errors = {}

    if not fs.exists(AM.APPS_DIR) then
        fs.makeDir(AM.APPS_DIR)
        return 0
    end

    local entries = fs.list(AM.APPS_DIR)
    table.sort(entries)

    for _, fname in ipairs(entries) do
        local full = AM.APPS_DIR .. "/" .. fname
        if (not fs.isDir(full)) and fname:match("%.lua$") then
            if kept and kept._file == full then
                AM.byId[kept.id] = kept
                table.insert(AM.list, kept)
            else
            local fn, lerr = loadfile(full, "t", _ENV)
            if not fn then
                table.insert(AM.errors, fname .. ": " .. tostring(lerr))
            else
                local ok, mod = pcall(fn)
                if not ok then
                    table.insert(AM.errors, fname .. ": " .. tostring(mod))
                elseif type(mod) == "table" and type(mod.id) == "string" and mod.id ~= "" then
                    mod._file = full
                    mod.version = tostring(mod.version or "1.0.0")
                    mod.order = tonumber(mod.order) or 50
                    AM.byId[mod.id] = mod
                    table.insert(AM.list, mod)
                else
                    table.insert(AM.errors, fname .. ": invalid app manifest")
                end
            end
            end
        end
    end

    table.sort(AM.list, function(a, b)
        if a.order ~= b.order then return a.order < b.order end
        return tostring(a.id) < tostring(b.id)
    end)

    return #AM.list
end

function AM.get(id)
    return AM.byId[id]
end

function AM.canAccess(ctx, app)
    if not app then return false end
    if app.localOnly then
        if ctx.auth.status ~= "active" then return false end
        if app.masterOnly then return ctx.auth.isMaster == true end
        if app.authKey then return ctx.auth.apps[app.authKey] == true end
        return true
    end
    if app.masterOnly then
        return (ctx.auth.status == "active") and (ctx.auth.isMaster == true)
    end
    return true
end

function AM.getDesktopApps(ctx)
    local out = {}
    for _, app in ipairs(AM.list) do
        if app.showOnDesktop ~= false then
            if (not app.masterOnly) or (ctx.auth.status == "active" and ctx.auth.isMaster) then
                table.insert(out, app)
            end
        end
    end
    local custom = ctx and ctx.cfg and ctx.cfg.appOrder
    if type(custom) == "table" and #custom > 0 then
        local rank = {}
        for i, id in ipairs(custom) do
            if type(id) == "string" and rank[id] == nil then rank[id] = i end
        end
        table.sort(out, function(a, b)
            local ra, rb = rank[a.id], rank[b.id]
            if ra and rb then return ra < rb end
            if ra then return true end
            if rb then return false end
            if a.order ~= b.order then return a.order < b.order end
            return tostring(a.id) < tostring(b.id)
        end)
    end
    return out
end

local function buildNormalizedOrder(ctx)
    local vis = AM.getDesktopApps(ctx)
    local arr, seen = {}, {}
    for _, app in ipairs(vis) do
        table.insert(arr, app.id)
        seen[app.id] = true
    end
    local visCount = #arr
    -- 保留当前未显示但用户曾排序过的应用（例如仅本地管理员可见的 devices）
    local old = ctx.cfg.appOrder
    if type(old) == "table" then
        for _, id in ipairs(old) do
            if type(id) == "string" and not seen[id] then
                table.insert(arr, id)
                seen[id] = true
            end
        end
    end
    return arr, visCount
end

function AM.swapOrder(ctx, idA, idB)
    if not idA or not idB or idA == idB then return false end
    local arr, visCount = buildNormalizedOrder(ctx)
    local idxA, idxB = nil, nil
    for i = 1, visCount do
        if arr[i] == idA then idxA = i
        elseif arr[i] == idB then idxB = i end
    end
    if not idxA or not idxB then return false end
    arr[idxA], arr[idxB] = arr[idxB], arr[idxA]
    ctx.cfg.appOrder = arr
    ctx.saveCfg()
    return true
end

function AM.moveOrder(ctx, id, delta)
    if not id or not delta or delta == 0 then return nil end
    local arr, visCount = buildNormalizedOrder(ctx)
    local idx = nil
    for i = 1, visCount do
        if arr[i] == id then idx = i break end
    end
    if not idx then return nil end
    local target = math.max(1, math.min(visCount, idx + delta))
    if target == idx then return idx end
    table.remove(arr, idx)
    table.insert(arr, target, id)
    ctx.cfg.appOrder = arr
    ctx.saveCfg()
    return target
end

function AM.moveOrderTop(ctx, id)
    if not id then return nil end
    local arr, visCount = buildNormalizedOrder(ctx)
    local idx = nil
    for i = 1, visCount do
        if arr[i] == id then idx = i break end
    end
    if not idx or idx == 1 then return idx end
    table.remove(arr, idx)
    table.insert(arr, 1, id)
    ctx.cfg.appOrder = arr
    ctx.saveCfg()
    return 1
end

function AM.resetOrder(ctx)
    ctx.cfg.appOrder = {}
    ctx.saveCfg()
    return true
end

function AM.installCode(id, codeStr)
    if type(id) ~= "string" or not id:match("^[%w_%-]+$") then
        return false, "Invalid app ID"
    end
    if type(codeStr) ~= "string" or #codeStr < 16 then
        return false, "Empty app code"
    end
    -- 先编译预检，防止损坏代码写入 /apps/
    local fn, cerr = load(codeStr, id .. ".lua", "t", _ENV)
    if not fn then
        return false, "Syntax: " .. tostring(cerr):sub(1, 24)
    end
    local ok, mod = pcall(fn)
    if not ok then
        return false, "Load: " .. tostring(mod):sub(1, 28)
    end
    if type(mod) ~= "table" or type(mod.id) ~= "string" then
        return false, "Bad app manifest"
    end
    if not fs.exists(AM.APPS_DIR) then fs.makeDir(AM.APPS_DIR) end
    local path = AM.APPS_DIR .. "/" .. id .. ".lua"
    local f = fs.open(path, "w")
    if not f then return false, "Cannot write file" end
    f.write(codeStr)
    f.close()
    AM.reloadAll(id == "store" and nil or "store")
    return true, "OK"
end

function AM.uninstall(id)
    local app = AM.byId[id]
    if not app then return false, "Not found" end
    if app.system then return false, "System app" end
    if app._file and fs.exists(app._file) then
        fs.delete(app._file)
    end
    AM.reloadAll("store")
    return true, "Removed"
end

return AM
