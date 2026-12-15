-- ==========================================
-- Stealth OS v10.12.1 自动检查更新与系统 OTA 引擎 (/sys/updater.lua)
-- 职责：
--   1. 非阻塞后台定时检查（http.request 异步事件，不卡界面也不卡 rednet）：
--      - 检查云端应用商店 (/store/index.json) 是否有已装插件的新版本
--      - 检查系统镜像 (/manifest/pocket.json) 是否有内核/内置应用新版本
--   2. 支持一键 OTA 系统升级（先全部下载并语法预检，全部通过后再原子写入并重启）
-- ==========================================

local UPD = {
    OS_VERSION   = "10.12.1",
    STORE_URL    = "https://api.stealthos.tech/store/index.json",
    MANIFEST_URL = "https://get.stealthos.tech/manifest/pocket.json",
    GET_BASE     = "https://get.stealthos.tech",

    appUpdates     = {},  -- [id] = { id, oldVer, newVer, item }
    appUpdateCount = 0,
    cloudApps      = nil, -- 最近一次拉取到的云端商店清单缓存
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

function UPD.recomputeAppUpdates(ctx)
    local ups, cnt = {}, 0
    if type(UPD.cloudApps) == "table" then
        for _, item in ipairs(UPD.cloudApps) do
            if type(item) == "table" and type(item.id) == "string" then
                local inst = ctx.apps.get(item.id)
                local reqOs = item.min_os or item.minOs
                if inst and UPD.cmpVer(item.version, inst.version) > 0 and UPD.meetsMinOs(reqOs) then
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
        -- 开机后延迟 5 秒首次检查，避开启动高峰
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

function UPD.checkNowSync(ctx)
    if not ctx.net.httpEnabled() then
        UPD.lastStatus = ctx.tr("st_no_http")
        return false, UPD.lastStatus
    end
    UPD.checking = true
    UPD.pendingUrls = {}
    UPD.lastStatus = ctx.tr("upd_checking")
    ctx.redraw()

    local ok1, _, data1 = ctx.net.httpGetJson(UPD.STORE_URL)
    if ok1 and type(data1) == "table" and type(data1.apps) == "table" then
        UPD.cloudApps = data1.apps
    end

    local ok2, _, data2 = ctx.net.httpGetJson(UPD.MANIFEST_URL)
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

-- 一键系统 OTA 升级（原子预检：全部下载并编译校验通过后再写入磁盘并重启）
function UPD.applyOsUpdate(ctx, onStep)
    if not ctx.net.httpEnabled() then
        return false, ctx.tr("st_no_http")
    end
    if onStep then onStep(ctx.tr("stg_fetch") or "Fetching manifest...") end

    local ok, _, manifest = ctx.net.httpGetJson(UPD.MANIFEST_URL)
    if not ok or type(manifest) ~= "table" or type(manifest.files) ~= "table" then
        return false, ctx.tr("st_bad_json")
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
        local fok, _, body = ctx.net.httpGet(url)
        if not fok or type(body) ~= "string" or #body == 0 then
            return false, "DL fail: " .. path
        end
        if path:match("%.lua$") then
            local fn, cerr = load(body, path)
            if not fn then
                return false, "Syntax err: " .. path .. " (" .. tostring(cerr):sub(1, 18) .. ")"
            end
        end
        table.insert(downloaded, { path = path, body = body })
    end

    for _, d in ipairs(downloaded) do
        local dir = fs.getDir(d.path)
        if dir and dir ~= "" and not fs.exists(dir) then fs.makeDir(dir) end
        local f = fs.open(d.path, "w")
        if not f then return false, "Write fail: " .. d.path end
        f.write(d.body)
        f.close()
    end

    return true, tostring(manifest.version or "latest")
end

return UPD
