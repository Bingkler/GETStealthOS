-- ==========================================
-- Stealth OS v11.4.3 自动检查更新与系统 OTA 引擎 (/sys/updater.lua)
-- 特性：
--   1. 非阻塞后台定时检查云端商店与系统版本清单
--   2. 一键 OTA 升级优先走单请求打包通道 (/bundle/pocket.json)，1 次请求拉完所有文件；
--      自动降级为逐文件下载 + 3 次自动重试 + 复用已拉取清单缓存，彻底解决多文件丢包与误报 JSON 错误
-- ==========================================

local DEV = require("sys.device")

local UPD = {
    OS_VERSION   = "11.4.3",
    DEVICE_TYPE  = DEV.type or "pocket",
    STORE_URL    = "https://api.stealthos.tech/store/index.json",
    MANIFEST_URL = "https://get.stealthos.tech/manifest/" .. (DEV.type or "pocket") .. ".json",
    BUNDLE_URL   = "https://get.stealthos.tech/bundle/" .. (DEV.type or "pocket") .. ".json",
    GET_BASE     = "https://get.stealthos.tech",

    appUpdates     = {},  -- [id] = { id, oldVer, newVer, item }
    appUpdateCount = 0,
    cloudApps      = nil,
    osUpdate       = nil, -- nil 或 { version = "10.x.x", files = {...} }

    checking       = false,
    pendingUrls    = {},
    nextCheckAt    = 0,
    lastCheckAt    = 0,
    lastStatus     = "",
    notifiedSig    = ""
}

function UPD.cmpVer(a, b)
    local function parts(s)
        local r = {}
        for num in tostring(s or "0"):gmatch("%d+") do table.insert(r, tonumber(num) or 0) end
        return r
    end
    local pa, pb = parts(a), parts(b)
    local n = math.max(#pa, #pb, 3)
    for i = 1, n do
        local va, vb = pa[i] or 0, pb[i] or 0
        if va ~= vb then return (va > vb) and 1 or -1 end
    end
    return 0
end

function UPD.meetsMinOs(minVer)
    if type(minVer) ~= "string" or minVer == "" then return true end
    return UPD.cmpVer(UPD.OS_VERSION, minVer) >= 0
end


function UPD.checkAppCompat(item)
    if type(item) ~= "table" then return true, "ok", nil, nil end
    local comp = item.compat
    if type(comp) == "table" then
        local req = comp[UPD.DEVICE_TYPE]
        if type(req) ~= "string" or req == "" then
            return false, "device", nil, comp
        end
        if not UPD.meetsMinOs(req) then
            return false, "version", req, comp
        end
        return true, "ok", req, comp
    end
    local mv = item.min_os or item.minOs
    if type(mv) == "string" and mv ~= "" then
        if not UPD.meetsMinOs(mv) then
            return false, "version", mv, nil
        end
        return true, "ok", mv, nil
    end
    return true, "ok", nil, nil
end

function UPD.recomputeAppUpdates(ctx)
    local ups, cnt = {}, 0
    if type(UPD.cloudApps) == "table" then
        for _, item in ipairs(UPD.cloudApps) do
            if type(item) == "table" and type(item.id) == "string" then
                local inst = ctx.apps.get(item.id)
                local okComp = UPD.checkAppCompat(item)
                if inst and UPD.cmpVer(item.version, inst.version) > 0 and okComp then
                    ups[item.id] = {
                        id = item.id,
                        oldVer = tostring(inst.version or "?"),
                        newVer = tostring(item.version or "?"),
                        item = item
                    }
                    cnt = cnt + 1
                end
            end
        end
    end
    UPD.appUpdates = ups
    UPD.appUpdateCount = cnt
    return cnt
end

local function buildSig()
    local ids = {}
    for id in pairs(UPD.appUpdates) do table.insert(ids, id) end
    table.sort(ids)
    local osVer = UPD.osUpdate and tostring(UPD.osUpdate.version) or ""
    return osVer .. "|" .. table.concat(ids, ",")
end

local function finalizeCheck(ctx)
    UPD.checking = false
    UPD.lastCheckAt = ctx.now()
    UPD.recomputeAppUpdates(ctx)

    local hasOs = (UPD.osUpdate ~= nil)
    local appCnt = UPD.appUpdateCount
    if hasOs and appCnt > 0 then
        UPD.lastStatus = ctx.tr("upd_found_both", UPD.osUpdate.version, appCnt)
    elseif hasOs then
        UPD.lastStatus = ctx.tr("upd_found_os", UPD.osUpdate.version)
    elseif appCnt > 0 then
        UPD.lastStatus = ctx.tr("upd_found_apps", appCnt)
    else
        UPD.lastStatus = ctx.tr("upd_up_to_date")
    end

    if hasOs or appCnt > 0 then
        local sig = buildSig()
        if sig ~= UPD.notifiedSig then
            UPD.notifiedSig = sig
            if ctx.toast then ctx.toast(UPD.lastStatus) end
        end
    end
end

function UPD.scheduleNext(ctx, delaySec)
    if delaySec then
        UPD.nextCheckAt = ctx.now() + delaySec
        return
    end
    local mins = tonumber(ctx.cfg.autoUpdateMin)
    if mins == nil then mins = 30 end
    if mins <= 0 then
        UPD.nextCheckAt = 0
    else
        UPD.nextCheckAt = ctx.now() + mins * 60
    end
end

function UPD.startAsyncCheck(ctx)
    if not ctx.net.httpEnabled() or not http or type(http.request) ~= "function" then
        UPD.lastStatus = ctx.tr("st_no_http")
        UPD.scheduleNext(ctx)
        return false
    end
    if UPD.checking then return true end

    UPD.checking = true
    UPD.pendingUrls = {
        [UPD.STORE_URL] = true,
        [UPD.MANIFEST_URL] = true
    }
    UPD.lastStatus = ctx.tr("upd_checking")
    UPD.scheduleNext(ctx)

    pcall(http.request, UPD.STORE_URL)
    pcall(http.request, UPD.MANIFEST_URL)
    return true
end

function UPD.tick(ctx)
    if not ctx.cfg.cloudActivated then return end
    local mins = tonumber(ctx.cfg.autoUpdateMin)
    if mins == nil then mins = 30 end
    if mins <= 0 then return end

    local t = ctx.now()
    if UPD.nextCheckAt == 0 then
        UPD.nextCheckAt = t + 5
        return
    end
    if t >= UPD.nextCheckAt and not UPD.checking then
        UPD.startAsyncCheck(ctx)
    end
end

function UPD.handleHttpEvent(ctx, ev, url, handle)
    if not UPD.pendingUrls[url] then return false end
    UPD.pendingUrls[url] = nil

    if ev == "http_success" and handle then
        local code = handle.getResponseCode and handle.getResponseCode() or 200
        local body = handle.readAll() or ""
        handle.close()
        if code >= 200 and code < 300 and textutils.unserializeJSON then
            local ok, data = pcall(textutils.unserializeJSON, body)
            if ok and type(data) == "table" then
                if url == UPD.STORE_URL and type(data.apps) == "table" then
                    UPD.cloudApps = data.apps
                elseif url == UPD.MANIFEST_URL and type(data.version) == "string" and type(data.files) == "table" then
                    if data.version ~= "" and UPD.cmpVer(data.version, UPD.OS_VERSION) > 0 then
                        UPD.osUpdate = { version = data.version, files = data.files }
                    else
                        UPD.osUpdate = nil
                    end
                end
            end
        end
    elseif handle and handle.close then
        pcall(handle.close)
    end

    if next(UPD.pendingUrls) == nil then
        finalizeCheck(ctx)
        return true
    end
    return false
end

local function getJsonRetry(ctx, url, tries)
    local lastCode, lastData = 0, "Network error"
    for attempt = 1, (tries or 3) do
        local ok, code, data = ctx.net.httpGetJson(url)
        if ok and type(data) == "table" then return true, code, data end
        lastCode, lastData = code, data
        if attempt < (tries or 3) then sleep(0.6 * attempt) end
    end
    return false, lastCode, lastData
end

local function getTextRetry(ctx, url, tries)
    local lastCode, lastBody = 0, "Network error"
    for attempt = 1, (tries or 3) do
        local ok, code, body = ctx.net.httpGet(url)
        if ok and type(body) == "string" and #body > 0 then return true, code, body end
        lastCode, lastBody = code, body
        if attempt < (tries or 3) then sleep(0.6 * attempt) end
    end
    return false, lastCode, lastBody
end

function UPD.checkNowSync(ctx)
    if not ctx.net.httpEnabled() then
        UPD.lastStatus = ctx.tr("st_no_http")
        return false, UPD.lastStatus
    end
    UPD.checking = true
    UPD.pendingUrls = {}
    UPD.lastStatus = ctx.tr("upd_checking")
    ctx.redraw()

    local ok1, _, data1 = getJsonRetry(ctx, UPD.STORE_URL, 2)
    if ok1 and type(data1) == "table" and type(data1.apps) == "table" then
        UPD.cloudApps = data1.apps
    end

    local ok2, _, data2 = getJsonRetry(ctx, UPD.MANIFEST_URL, 2)
    if ok2 and type(data2) == "table" and type(data2.version) == "string" and type(data2.files) == "table" then
        if data2.version ~= "" and UPD.cmpVer(data2.version, UPD.OS_VERSION) > 0 then
            UPD.osUpdate = { version = data2.version, files = data2.files }
        else
            UPD.osUpdate = nil
        end
    end

    UPD.scheduleNext(ctx)
    finalizeCheck(ctx)
    return (ok1 or ok2), UPD.lastStatus
end

local function validateAndWrite(downloaded, onStep)
    local needBytes, oldBytes = 0, 0
    for _, d in ipairs(downloaded) do
        needBytes = needBytes + #d.body
        if fs.exists(d.path) and not fs.isDir(d.path) then
            oldBytes = oldBytes + (fs.getSize(d.path) or 0)
        end
        if d.path:match("%.lua$") then
            local fn, cerr = load(d.body, d.path, "t", _ENV)
            if not fn then
                return false, "Syntax: " .. d.path .. " (" .. tostring(cerr):sub(1, 18) .. ")"
            end
        end
    end
    local freeBytes = fs.getFreeSpace and fs.getFreeSpace("/") or 9999999
    if type(freeBytes) == "number" and (freeBytes + oldBytes) < (needBytes + 4096) then
        local shortKb = math.ceil((needBytes + 4096 - freeBytes - oldBytes) / 1024)
        return false, string.format("Disk full! Free %dKB more", shortKb)
    end
    if onStep then onStep("Writing " .. tostring(#downloaded) .. " files...") end
    for _, d in ipairs(downloaded) do
        local dir = fs.getDir(d.path)
        if dir and dir ~= "" and not fs.exists(dir) then fs.makeDir(dir) end
        if fs.exists(d.path) and not fs.isDir(d.path) then
            pcall(fs.delete, d.path)
        end
        local okW, errW = pcall(function()
            local f = fs.open(d.path, "w")
            if not f then error("open fail", 0) end
            f.write(d.body)
            f.close()
        end)
        if not okW then
            return false, "Disk err(" .. d.path .. "): " .. tostring(errW):sub(1, 20)
        end
    end
    return true, nil
end

-- 一键系统 OTA 升级（优先单请求打包通道 /bundle/pocket.json，自动降级为 3 次重试逐文件下载）
function UPD.applyOsUpdate(ctx, onStep)
    if not ctx.net.httpEnabled() then
        return false, ctx.tr("st_no_http")
    end

    -- 通道 1：单请求打包下载（1 次 HTTP 请求下载全部 16 个文件，彻底避免多请求中途断连）
    if onStep then onStep("Downloading OS bundle...") end
    local bok, _, bdata = getJsonRetry(ctx, UPD.BUNDLE_URL, 2)
    if bok and type(bdata) == "table" and bdata.ok and type(bdata.files) == "table" and #bdata.files > 0 then
        local downloaded = {}
        local validBundle = true
        for _, item in ipairs(bdata.files) do
            if type(item) == "table" and type(item.path) == "string" and type(item.content) == "string" and #item.content > 0 then
                table.insert(downloaded, { path = item.path, body = item.content })
            else
                validBundle = false
                break
            end
        end
        if validBundle and #downloaded > 0 then
            local wok, werr = validateAndWrite(downloaded, onStep)
            if not wok then return false, werr end
            return true, tostring(bdata.version or "latest")
        end
    end

    -- 通道 2：回退至 manifest + 逐文件 3 次重试下载（优先复拉清单，失败时复用已缓存的 UPD.osUpdate）
    if onStep then onStep("Fetching manifest...") end
    local ok, code, manifest = getJsonRetry(ctx, UPD.MANIFEST_URL, 3)
    if not ok or type(manifest) ~= "table" or type(manifest.files) ~= "table" then
        if UPD.osUpdate and type(UPD.osUpdate.files) == "table" and #UPD.osUpdate.files > 0 then
            manifest = UPD.osUpdate
        else
            local errHint = (type(manifest) == "string" and manifest ~= "") and manifest or ("HTTP " .. tostring(code))
            return false, "Manifest err: " .. errHint
        end
    end

    local files = manifest.files
    local total = #files
    if total == 0 then return false, "Empty manifest" end

    local downloaded = {}
    for i, item in ipairs(files) do
        local path = tostring(item.path or "")
        local url = tostring(item.url or "")
        if not url:find("^https?://") then
            url = UPD.GET_BASE .. "/" .. url:gsub("^/+", "")
        end
        if onStep then
            onStep(string.format("[%d/%d] %s", i, total, path))
        end
        local fok, fcode, body = getTextRetry(ctx, url, 3)
        if not fok then
            local reason = (type(body) == "string" and body ~= "") and body or ("HTTP " .. tostring(fcode))
            return false, "DL fail " .. path .. ": " .. reason
        end
        table.insert(downloaded, { path = path, body = body })
    end

    local wok, werr = validateAndWrite(downloaded, onStep)
    if not wok then return false, werr end
    return true, tostring(manifest.version or "latest")
end

return UPD
