-- ==========================================
-- Stealth OS v11.4.2 核心内核 (Pocket + Tablet 生态统一内核) (Aurora Tactile + Cinema/Cluster)
-- 升级：
--   1. 支持 WebSocket (websocket_success/failure/message/closed) 与扬声器 (speaker_audio_empty)
--      事件无阻塞透传至前台应用 (app.onEvent)，使 Stealth Cinema 原生集成进桌面事件循环
--   2. 支持共享主屏让权/收回 (ctx.suspendDisplay / ctx.resumeDisplay) 与影院防误熄屏锁 (ctx.setCinemaActive)
--   3. 支持显式锁定平板日常主屏外设名 (ctx.setPrimaryMonitorSide)，兼容 1+11 共享主屏与 12+1 独立控屏
--   4. 支持播放期间向活跃应用透传全部屏幕触摸 (app.onMonitorTouch)
-- ==========================================

local DEV  = require("sys.device")
local LANG = require("sys.lang")
local UI   = require("sys.ui")
local NBT  = require("sys.nbt")
local NET  = require("sys.net")
local AM   = require("sys.app_manager")
local UPD  = require("sys.updater")
local SFX  = require("sys.sfx")
local VKB  = require("sys.vkb")

local K = {}

local CFG_V10 = "stealth_cfg_v10.dat"
local CFG_V9  = "stealth_cfg_v9.dat"
local CFG_V8  = "stealth_cfg_v8.dat"
local DEFAULT_API = "https://api.stealthos.tech"
local CORE_APPS = { "player", "world", "rules", "datapack", "setting" }

local S = {
    cfg = {
        ver = 10,
        lang = "zh_cn",
        langSet = false,
        theme = "midnight",
        sfxMode = "normal",
        pin = nil,
        locks = { player = false, world = false, rules = false, datapack = false, setting = false },
        cloudUrl = DEFAULT_API,
        autoUpdateMin = 30,
        appOrder = {},
        cloudActivated = false,
        cloudUser = nil,
        cloudEmail = nil,
        cloudToken = nil,
        cloudTags = {},
        localPrompted = false,
        localNodeId = nil,
        localServerName = nil,
        localAdminMcId = nil,
        owner = nil,
        tabletBound = false,
        pairedPocketCid = nil,
        pairedOwner = nil,
        displayPref = "auto",
        scalePref = "auto",
        primaryMonSide = nil,
        wall = nil
    },
    auth = {
        status = "none", owner = nil, isMaster = false,
        nodeId = nil, serverName = nil, adminMcId = nil,
        apps = { player = false, world = false, rules = false, datapack = false, setting = true }
    },
    setupLang = false,
    clipboard = "",
    pendingLaunch = nil,
    invLastCheck = 0,
    cld = {
        tab = "login",
        focus = "acc",
        acc = "", user = "", email = "", code = "", pass = "", pass2 = "",
        cdUntil = 0,
        msg = "", msgCol = colors.lightGray
    },
    probe = {
        state = nil,
        deadline = 0,
        manual = false,
        node = nil
    },
    ownerMode = nil,
    ownerInput = "", ownerMsg = "", ownerMsgCol = colors.lightGray,
    playerChoices = {},
    pinMode = nil,
    pinInput = "", pinMsg = "", pinMsgCol = colors.lightGray,
    otpExpires = 0, otpTarget = "",
    otpPending = nil,
    t2fa = { challenge = nil, expires = 0, input = "", msg = "", msgCol = colors.lightGray, busy = false },
    wallWiz = nil,
    pendingApp = nil, tempNewPin = nil,

    activeAppId = nil,
    deskPage = 1,
    deskEdit = false,
    deskEditSel = nil,
    deskMsg = nil, deskMsgUntil = 0,
    desktopInfo = { playerCount = 0, daytime = 0, pendingCount = 0 },
    appCrash = nil
}

local ctx = {}

local render, startTablet2FA
local function now() return os.epoch("utc") / 1000 end
local function tr(key, ...) return LANG.tr(S.cfg.lang, key, ...) end

local function clockStr(dt)
    local m = math.floor((((dt or 0) + 6000) % 24000) / 1000 * 60)
    return string.format("%02d:%02d", math.floor(m / 60), m % 60)
end

local function isOtp(m)
    return m == "otp_reg" or m == "otp_owner" or m == "otp_new_own"
end

local function otpPurpose(m)
    if m == "otp_reg" then return "reg_owner"
    elseif m == "otp_owner" then return "owner"
    elseif m == "otp_new_own" then return "new_owner_otp" end
    return nil
end

local function saveCfg()
    local f = fs.open(CFG_V10, "w")
    if f then f.write(textutils.serialize(S.cfg)) f.close() end
end

local function loadCfg()
    local src = fs.exists(CFG_V10) and CFG_V10 or (fs.exists(CFG_V9) and CFG_V9 or (fs.exists(CFG_V8) and CFG_V8 or nil))
    if src then
        local f = fs.open(src, "r")
        if f then
            local raw = f.readAll() f.close()
            local ok, t = pcall(textutils.unserialize, raw)
            if ok and type(t) == "table" and (t.ver == 8 or t.ver == 9 or t.ver == 10) then
                if LANG.DICT[t.lang] then S.cfg.lang = t.lang end
                S.cfg.langSet = (t.langSet == true)
                if type(t.pin) == "string" and #t.pin == 6 and t.pin:match("^%d+$") then S.cfg.pin = t.pin end
                if type(t.locks) == "table" then
                    for k, v in pairs(t.locks) do S.cfg.locks[k] = (v == true) end
                end
                if type(t.cloudUrl) == "string" and t.cloudUrl ~= "" then S.cfg.cloudUrl = t.cloudUrl end
                if t.ver == 10 then
                    S.cfg.cloudActivated = (t.cloudActivated == true)
                    S.cfg.cloudUser = t.cloudUser
                    S.cfg.cloudEmail = t.cloudEmail
                    S.cfg.cloudToken = t.cloudToken
                    if type(t.cloudTags) == "table" then S.cfg.cloudTags = t.cloudTags end
                    if type(t.autoUpdateMin) == "number" then S.cfg.autoUpdateMin = t.autoUpdateMin end
                    if type(t.appOrder) == "table" then S.cfg.appOrder = t.appOrder end
                    if UI.isValidTheme(t.theme) then S.cfg.theme = t.theme end
                    if t.sfxMode == "normal" or t.sfxMode == "soft" or t.sfxMode == "off" then S.cfg.sfxMode = t.sfxMode end
                    S.cfg.localPrompted = (t.localPrompted == true)
                    S.cfg.localNodeId = t.localNodeId
                    S.cfg.localServerName = t.localServerName
                    S.cfg.localAdminMcId = t.localAdminMcId
                    S.cfg.owner = t.owner
                    S.cfg.tabletBound = (t.tabletBound == true)
                    S.cfg.pairedPocketCid = t.pairedPocketCid
                    S.cfg.pairedOwner = t.pairedOwner
                    if t.displayPref == "auto" or t.displayPref == "builtin" then S.cfg.displayPref = t.displayPref end
                    if t.scalePref == "auto" or (type(t.scalePref) == "number" and t.scalePref >= 0.5 and t.scalePref <= 5.0) then S.cfg.scalePref = t.scalePref end
                    if type(t.primaryMonSide) == "string" and t.primaryMonSide ~= "" then S.cfg.primaryMonSide = t.primaryMonSide end
                    if type(t.wall) == "table" and t.wall.tl and t.wall.tr and t.wall.bl and t.wall.br then
                        S.cfg.wall = t.wall
                    end
                else
                    saveCfg()
                end
                if fs.exists("stealth_install_theme.dat") then
                    local tf = fs.open("stealth_install_theme.dat", "r")
                    local tc = tf and (tf.readAll() or ""):match("^%s*(.-)%s*$") or nil
                    if tf then tf.close() end
                    pcall(fs.delete, "stealth_install_theme.dat")
                    if UI.isValidTheme(tc) then
                        S.cfg.theme = tc
                        saveCfg()
                    end
                end
                return
            end
        end
    end
    local pickedTheme = nil
    if fs.exists("stealth_install_theme.dat") then
        local tf = fs.open("stealth_install_theme.dat", "r")
        local tc = tf and (tf.readAll() or ""):match("^%s*(.-)%s*$") or nil
        if tf then tf.close() end
        pcall(fs.delete, "stealth_install_theme.dat")
        if UI.isValidTheme(tc) then pickedTheme = tc end
    end
    if pickedTheme then S.cfg.theme = pickedTheme end
    if fs.exists("stealth_install_lang.dat") then
        local lf = fs.open("stealth_install_lang.dat", "r")
        local code = lf and (lf.readAll() or ""):match("^%s*(.-)%s*$") or nil
        if lf then lf.close() end
        pcall(fs.delete, "stealth_install_lang.dat")
        if code and LANG.DICT[code] then
            S.cfg.lang = code
            S.cfg.langSet = true
            S.setupLang = false
            saveCfg()
            return
        end
    end
    S.setupLang = true
end

local function desiredServerMode()
    if S.setupLang or not S.cfg.cloudActivated or S.auth.status ~= "active"
       or S.pinMode == "boot" or S.pinMode == "set1" or S.pinMode == "set2" then
        return "desktop", nil
    end
    if not S.activeAppId then return "desktop", nil end
    local app = AM.get(S.activeAppId)
    if app and app.localOnly and type(app.serverMode) == "function" then
        local ok, m, target = pcall(app.serverMode, ctx)
        if ok and m then return m, target end
    end
    return "desktop", nil
end

local function syncMode()
    if S.setupLang or not S.cfg.cloudActivated then return end
    if not NET.ensureModem() then return end
    if S.auth.status == "active" then
        local m, target = desiredServerMode()
        if m == "detail" and target then NET.send({ type = "select", player = target })
        else NET.send({ type = "mode", mode = m }) end
    elseif S.cfg.localNodeId or S.probe.state == "pending" or S.ownerMode == "setup" then
        NET.send({ type = "hello", needPlayers = (S.ownerMode == "setup"), cloudUser = S.cfg.cloudUser, cloudEmail = S.cfg.cloudEmail })
    end
end

local function heartbeat()
    if S.setupLang or not S.cfg.cloudActivated then return end
    if not NET.ensureModem() then return end
    local tMs = os.epoch("utc")
    if S.auth.status == "active" then
        local age = (NET.lastRx > 0) and (now() - NET.lastRx) or 999
        if age > 8.0 then
            NET.missedHb = (NET.missedHb or 0) + 1
            if NET.missedHb >= 2 then
                NET.serverId = nil
                NET.broadcastLocal({ type = "hello", needPlayers = false, cloudUser = S.cfg.cloudUser, cloudEmail = S.cfg.cloudEmail, t = tMs })
            end
        end
        local m, target = desiredServerMode()
        NET.send({ type = "hb", mode = m, player = (m == "detail") and target or nil, t = tMs })
    elseif S.cfg.localNodeId or S.probe.state == "pending" then
        if NET.lastRx == 0 or (now() - NET.lastRx) > 8.0 then
            NET.serverId = nil
            NET.broadcastLocal({ type = "hello", needPlayers = false, cloudUser = S.cfg.cloudUser, cloudEmail = S.cfg.cloudEmail, t = tMs })
        else
            NET.send({ type = "hello", needPlayers = false, cloudUser = S.cfg.cloudUser, cloudEmail = S.cfg.cloudEmail, t = tMs })
        end
    end
end

local function closeCurrentApp()
    if S.activeAppId then
        local cur = AM.get(S.activeAppId)
        if cur and type(cur.onClose) == "function" then pcall(cur.onClose, ctx) end
    end
    UI.setCinemaActive(false)
    if UI.suspended then UI.resumeDisplay() end
    if UI.wallActive then UI.exitWallMode() end
    UI.setAppScale(nil)
    VKB.hide()
    S.activeAppId = nil
    S.appCrash = nil
end

local function enterAppDirect(appId, launchData)
    local app = AM.get(appId)
    if not app then return end
    closeCurrentApp()
    S.activeAppId = appId
    if type(app.onOpen) == "function" then
        local ok, err = pcall(app.onOpen, ctx, launchData)
        if not ok then S.appCrash = { id = appId, err = tostring(err) } end
    end
    syncMode()
end

local function openApp(appId, launchData)
    local app = AM.get(appId)
    if not app then return end
    if not AM.canAccess(ctx, app) then
        S.deskMsg = (app.localOnly and S.auth.status ~= "active") and tr("loc_no_node") or tr("desk_dis")
        S.deskMsgUntil = now() + 2.5
        return
    end
    if S.cfg.locks[appId] then
        S.pendingApp, S.pendingLaunch, S.pinMode, S.pinInput = appId, launchData, "app", ""
        S.pinMsg, S.pinMsgCol = tr("pin_enter"), colors.yellow
        return
    end
    enterAppDirect(appId, launchData)
end

local function goHome()
    closeCurrentApp()
    syncMode()
end

local function lockNow()
    if not S.cfg.pin or not S.cfg.cloudActivated then return end
    SFX.play("lock")
    closeCurrentApp()
    S.pinMode, S.pinInput = "boot", ""
    S.pinMsg, S.pinMsgCol = tr("pin_locked_m"), colors.yellow
    S.pendingApp, S.tempNewPin, S.ownerMode = nil, nil, nil
    S.deskEdit, S.deskEditSel = false, nil
    S.probe.state = nil
    syncMode()
end

local function startLocalProbe(manual)
    closeCurrentApp()
    S.ownerMode, S.pinMode = nil, nil
    if not NET.ensureModem() then
        S.cfg.localPrompted = true
        saveCfg()
        S.probe.state = nil
        S.deskMsg, S.deskMsgUntil = tr("loc_nomodem"), now() + 3.0
        return
    end
    NET.resetLocal()
    S.probe.state = "scanning"
    S.probe.manual = (manual == true)
    S.probe.node = nil
    S.probe.deadline = now() + 2.2
    NET.probe()
end

local function unbindLocal()
    S.cfg.localNodeId = nil
    S.cfg.localServerName = nil
    S.cfg.localAdminMcId = nil
    S.cfg.owner = nil
    S.cfg.localPrompted = true
    saveCfg()
    NET.resetLocal()
    S.auth.status = "none"
    S.auth.owner = nil
    S.auth.isMaster = false
    S.auth.nodeId = nil
    S.auth.serverName = nil
    S.auth.adminMcId = nil
    S.auth.apps = { player = false, world = false, rules = false, datapack = false, setting = true }
    S.probe.state = nil
end

local function logoutCloud()
    unbindLocal()
    closeCurrentApp()
    S.cfg.cloudActivated = false
    S.cfg.cloudUser = nil
    S.cfg.cloudEmail = nil
    S.cfg.cloudToken = nil
    S.cfg.cloudTags = {}
    S.cfg.localPrompted = false
    S.cfg.tabletBound = false
    S.cfg.pairedPocketCid = nil
    S.cfg.pairedOwner = nil
    S.t2fa = { challenge = nil, expires = 0, input = "", msg = "", msgCol = colors.lightGray, busy = false }
    saveCfg()
    S.deskEdit, S.deskEditSel = false, nil
    S.cld.pass, S.cld.pass2, S.cld.code, S.cld.msg = "", "", "", ""
    S.cld.tab, S.cld.focus = "login", "acc"
    if DEV.type == "tablet" then startTablet2FA() end
end

local function drawField(x, y, fw, label, val, focused, masked, kind, keyName)
    local b = UI.buf
    b.setCursorPos(x, y) b.setTextColor(focused and colors.yellow or colors.lightGray)
    b.write(UI.clip(label, fw))
    local show = masked and string.rep("*", #val) or val
    if UI.ulen(show) > fw - 2 then show = ".." .. show:sub(-(fw - 4)) end
    local box = " " .. show .. (focused and "_" or "")
    b.setCursorPos(x, y + 1)
    b.setBackgroundColor(focused and colors.blue or colors.gray)
    b.setTextColor(colors.white)
    b.write(box .. string.rep(" ", math.max(0, fw - UI.ulen(box))))
    b.setBackgroundColor(colors.black)
    UI.addHit(x, x + fw - 1, y, y + 1, kind, keyName)
end

local function renderCloudAuth()
    local b, w, h = UI.buf, UI.w, UI.h
    local isLog = (S.cld.tab == "login")
    local isReg = (S.cld.tab == "reg")
    local isRst = (S.cld.tab == "reset")

    UI.header(ctx, tr(isRst and "cld_reset_t" or "cld_title"), isRst and colors.orange or colors.blue, isRst and colors.black or colors.white, false)

    local tw2 = math.floor((w - 3) / 2)
    UI.btn(2,       2, UI.center(tr("cld_tab_login"), tw2), isLog and colors.cyan or colors.gray, isLog and colors.black or colors.white, "cld_tab", "login")
    UI.btn(3 + tw2, 2, UI.center(tr("cld_tab_reg"),   tw2), isReg and colors.lime or colors.gray, isReg and colors.black or colors.white, "cld_tab", "reg")

    local msgY = 16
    if isLog then
        drawField(2, 4, w - 2, tr("cld_acc"),  S.cld.acc,  S.cld.focus == "acc",  false, "cld_focus", "acc")
        drawField(2, 7, w - 2, tr("cld_pass"), S.cld.pass, S.cld.focus == "pass", true,  "cld_focus", "pass")
        UI.btn(2, 10, UI.center(tr("cld_login_btn"),  w - 2), colors.lime,   colors.black, "cld_submit", nil)
        UI.btn(2, 12, UI.center(tr("cld_forgot_btn"), w - 2), colors.orange, colors.black, "cld_forgot", nil)
        msgY = 14
    elseif isReg then
        drawField(2, 3, w - 2, tr("cld_user"),  S.cld.user,  S.cld.focus == "user",  false, "cld_focus", "user")
        drawField(2, 5, w - 2, tr("cld_email"), S.cld.email, S.cld.focus == "email", false, "cld_focus", "email")

        local cd = math.max(0, math.ceil(S.cld.cdUntil - now()))
        local sendLbl = (cd > 0) and string.format(" %ds ", cd) or (" " .. tr("cld_send") .. " ")
        local sw = UI.ulen(sendLbl)
        drawField(2, 7, w - 3 - sw, tr("cld_code"), S.cld.code, S.cld.focus == "code", false, "cld_focus", "code")
        UI.btn(w - sw + 1, 8, sendLbl, cd > 0 and colors.gray or colors.orange, colors.black, "cld_send_code", nil)

        drawField(2,  9, w - 2, tr("cld_pass"),  S.cld.pass,  S.cld.focus == "pass",  true, "cld_focus", "pass")
        drawField(2, 11, w - 2, tr("cld_pass2"), S.cld.pass2, S.cld.focus == "pass2", true, "cld_focus", "pass2")
        UI.btn(2, 14, UI.center(tr("cld_reg_btn"), w - 2), colors.lime, colors.black, "cld_submit", nil)
        msgY = 16
    else
        drawField(2, 4, w - 2, tr("cld_email"), S.cld.email, S.cld.focus == "email", false, "cld_focus", "email")

        local cd = math.max(0, math.ceil(S.cld.cdUntil - now()))
        local sendLbl = (cd > 0) and string.format(" %ds ", cd) or (" " .. tr("cld_send") .. " ")
        local sw = UI.ulen(sendLbl)
        drawField(2, 6, w - 3 - sw, tr("cld_code"), S.cld.code, S.cld.focus == "code", false, "cld_focus", "code")
        UI.btn(w - sw + 1, 7, sendLbl, cd > 0 and colors.gray or colors.orange, colors.black, "cld_send_code", nil)

        drawField(2,  8, w - 2, tr("cld_new_pass"),  S.cld.pass,  S.cld.focus == "pass",  true, "cld_focus", "pass")
        drawField(2, 10, w - 2, tr("cld_new_pass2"), S.cld.pass2, S.cld.focus == "pass2", true, "cld_focus", "pass2")
        UI.btn(2, 13, UI.center(tr("cld_reset_btn"), w - 2), colors.orange, colors.black, "cld_submit", nil)
        msgY = 15
    end

    local fb = {}
    UI.pushWrapped(fb, "", S.cld.msg ~= "" and S.cld.msg or tr("cld_hint"), S.cld.msg ~= "" and S.cld.msgCol or colors.gray, w - 2)
    for i = 1, math.min(2, #fb) do
        b.setCursorPos(2, msgY + i - 1) b.setTextColor(fb[i].color) b.write(UI.clip(fb[i].text, w - 2))
    end

    UI.footerBar(colors.gray)
    UI.btn(1, h, " " .. tr("back") .. " ", colors.orange, colors.black, "sys_cld_to_lang", nil)
    local clrLbl = " " .. tr("clr") .. " "
    UI.btn(w - UI.ulen(clrLbl) + 1, h, clrLbl, colors.red, colors.white, "cld_clr_field", nil)
end

startTablet2FA = function()
    S.t2fa.input = ""
    S.t2fa.challenge = nil
    S.t2fa.busy = true
    S.t2fa.msg, S.t2fa.msgCol = tr("tab_2fa_wait"), colors.yellow
    if ctx.redraw then ctx.redraw() end
    if not NET.httpEnabled() then
        S.t2fa.busy = false
        S.t2fa.msg, S.t2fa.msgCol = tr("cld_no_http"), colors.red
        return
    end
    local base = NET.cleanBaseUrl(S.cfg.cloudUrl)
    if base == "" then base = DEFAULT_API end
    local ok, _, res = NET.httpPostJson(base .. "/device/tablet/init", {
        tablet_cid = os.getComputerID(),
        label = "Tablet #" .. tostring(os.getComputerID())
    })
    S.t2fa.busy = false
    if ok and type(res) == "table" and res.challenge_code then
        S.t2fa.challenge = tostring(res.challenge_code)
        S.t2fa.expires = now() + (tonumber(res.ttl) or 300)
        S.t2fa.msg, S.t2fa.msgCol = tr("tab_2fa_hint"), colors.lightGray
    else
        S.t2fa.msg, S.t2fa.msgCol = tostring(res), colors.red
    end
end

local function submitTablet2FA()
    if S.t2fa.busy or not S.t2fa.challenge then return end
    if #S.t2fa.input ~= 6 then return end
    S.t2fa.busy = true
    S.t2fa.msg, S.t2fa.msgCol = tr("tab_2fa_ver"), colors.yellow
    ctx.redraw()
    local base = NET.cleanBaseUrl(S.cfg.cloudUrl)
    if base == "" then base = DEFAULT_API end
    local ok, _, res = NET.httpPostJson(base .. "/device/tablet/finalize", {
        challenge_code = S.t2fa.challenge,
        confirm_code = S.t2fa.input,
        tablet_cid = os.getComputerID()
    })
    S.t2fa.busy = false
    if ok and type(res) == "table" and res.ok and res.token then
        S.cfg.cloudActivated = true
        S.cfg.cloudToken = res.token
        S.cfg.cloudUser = (res.user and res.user.username) or "User"
        S.cfg.cloudEmail = (res.user and res.user.email) or ""
        S.cfg.cloudTags = (res.user and type(res.user.tags) == "table") and res.user.tags or {}
        S.cfg.tabletBound = true
        S.cfg.pairedPocketCid = tonumber(res.paired_pocket_cid)
        S.cfg.pairedOwner = tostring(res.paired_owner or "")
        saveCfg()
        SFX.play("unlock")
        S.deskMsg, S.deskMsgUntil = tr("tab_2fa_ok", S.cfg.pairedPocketCid or 0), now() + 4.5
        if not S.cfg.pin then
            S.pinMode, S.pinInput, S.tempNewPin = "set1", "", nil
            S.pinMsg, S.pinMsgCol = tr("pin_set1"), colors.cyan
        elseif not S.cfg.localPrompted then
            startLocalProbe(false)
        end
    else
        SFX.play("error")
        S.t2fa.input = ""
        S.t2fa.msg, S.t2fa.msgCol = tostring(res), colors.red
    end
end

local function renderTablet2FA()
    local b, w, h = UI.buf, UI.w, UI.h
    UI.header(ctx, tr("tab_2fa_hdr"), colors.blue, colors.white, false)

    local bw = math.min(44, w - 2)
    local bx = math.floor((w - bw) / 2) + 1
    local tall = (h >= 22)

    b.setCursorPos(bx, 2) b.setTextColor(colors.cyan) b.write(UI.clip(tr("tab_2fa_step1"), bw))

    UI.card(bx, 3, bw, 3, colors.cyan, colors.gray)
    b.setBackgroundColor(colors.gray)
    local cDisp = S.t2fa.challenge and (S.t2fa.challenge:sub(1, 3) .. "   " .. S.t2fa.challenge:sub(4, 6)) or "... ..."
    local rem = S.t2fa.challenge and math.max(0, math.ceil(S.t2fa.expires - now())) or 0
    local regW = math.max(9, UI.ulen(tr("tab_2fa_regen")) + 4)
    b.setCursorPos(bx + 2, 4) b.setTextColor(colors.yellow) b.write(UI.center(cDisp, bw - 3 - regW))
    UI.bigBtn(bx + bw - regW, 3, regW, 3, tr("tab_2fa_regen"), colors.blue, colors.white, "t2fa_regen", nil)
    b.setBackgroundColor(colors.gray)
    b.setCursorPos(bx + 2, 5) b.setTextColor(colors.lightGray)
    b.write(UI.center(string.format("TAB #%d · %ds", os.getComputerID(), rem), bw - 3 - regW))
    b.setBackgroundColor(colors.black)

    UI.card(bx, 7, bw, 2, colors.lime, colors.gray)
    b.setBackgroundColor(colors.gray)
    b.setCursorPos(bx + 2, 7) b.setTextColor(colors.yellow)
    b.write(UI.clip(tr("tab_2fa_step2"), bw - 3))
    local slots = {}
    for i = 1, 6 do
        local ch = (i <= #S.t2fa.input) and S.t2fa.input:sub(i, i) or "_"
        table.insert(slots, "[" .. ch .. "]")
    end
    b.setCursorPos(bx + 2, 8) b.setTextColor(#S.t2fa.input == 6 and colors.lime or colors.white)
    b.write(UI.center(table.concat(slots, " "), bw - 3))
    b.setBackgroundColor(colors.black)

    local pad = {
        { { "1", "d", "1" }, { "2", "d", "2" }, { "3", "d", "3" }, { "4", "d", "4" }, { "5", "d", "5" }, { "C",  "clr", nil } },
        { { "6", "d", "6" }, { "7", "d", "7" }, { "8", "d", "8" }, { "9", "d", "9" }, { "0", "d", "0" }, { "<-", "del", nil } }
    }
    local keyH = 2
    local gapY = 1
    local kw = math.max(4, math.floor((bw - 5) / 6))
    local totW = kw * 6 + 5
    local sx = math.floor((w - totW) / 2) + 1
    local padY = 10
    for rIdx, row in ipairs(pad) do
        local ky = padY + (rIdx - 1) * (keyH + gapY)
        for cIdx, kItem in ipairs(row) do
            local kx = sx + (cIdx - 1) * (kw + 1)
            local bg = (kItem[2] == "clr") and colors.orange or ((kItem[2] == "del") and colors.red or colors.gray)
            local fg = (bg == colors.orange) and colors.black or colors.white
            UI.bigBtn(kx, ky, kw, keyH, kItem[1], bg, fg, "t2fa_" .. kItem[2], kItem[3])
        end
    end

    local actY = 16
    local actH = tall and 3 or 2
    local ready = (#S.t2fa.input == 6 and not S.t2fa.busy)
    UI.bigBtn(bx, actY, bw, actH, tr("tab_2fa_btn"), ready and colors.lime or colors.gray, ready and colors.black or colors.lightGray, "t2fa_submit", nil)

    local msgY = actY + actH
    if S.t2fa.msg ~= "" and msgY < h then
        b.setCursorPos(bx, tall and math.min(h - 1, msgY + 1) or msgY)
        b.setTextColor(S.t2fa.msgCol or colors.lightGray)
        b.write(UI.center(S.t2fa.msg, bw))
    end

    UI.footerBar(colors.gray)
    local lgLbl = "  " .. tr("lang_cur") .. "  "
    UI.btn(1, h, lgLbl, colors.orange, colors.black, "t2fa_lang", nil)
    local scPref = S.cfg.scalePref or "auto"
    local scLbl = " " .. tr("tab_scale_lbl", scPref == "auto" and tr("tab_scale_auto") or (tostring(scPref) .. "x")) .. " "
    UI.btn(math.max(2, w - UI.ulen(scLbl)), h, scLbl, colors.purple, colors.white, "sys_cycle_scale", nil)
    b.setBackgroundColor(colors.black)
end

local function finishCloudAuth(data)
    S.cfg.cloudActivated = true
    S.cfg.cloudToken = data.token
    S.cfg.cloudUser = data.user and data.user.username or S.cld.acc
    S.cfg.cloudEmail = data.user and data.user.email or S.cld.email
    S.cfg.cloudTags = (data.user and type(data.user.tags) == "table") and data.user.tags or {}
    S.cld.pass, S.cld.pass2, S.cld.code = "", "", ""
    saveCfg()

    if DEV.type == "tablet" and not S.cfg.tabletBound then
        startTablet2FA()
        return
    end
    if not S.cfg.pin then
        S.pinMode, S.pinInput, S.tempNewPin = "set1", "", nil
        S.pinMsg, S.pinMsgCol = tr("pin_set1"), colors.cyan
    elseif not S.cfg.localPrompted then
        startLocalProbe(false)
    end
end

local function doCloudSendCode()
    if not NET.httpEnabled() then S.cld.msg, S.cld.msgCol = tr("cld_no_http"), colors.red return end
    if now() < S.cld.cdUntil then return end
    local email = S.cld.email:match("^%s*(.-)%s*$")
    if email == "" then S.cld.msg, S.cld.msgCol = tr("cld_need_all"), colors.red return end
    local purpose = (S.cld.tab == "reset") and "reset" or "register"
    S.cld.msg, S.cld.msgCol = tr("cld_sending"), colors.yellow
    ctx.redraw()
    local base = NET.cleanBaseUrl(S.cfg.cloudUrl)
    if base == "" then base = DEFAULT_API end
    local ok, _, res = NET.httpPostJson(base .. "/auth/send-code", { email = email, purpose = purpose })
    if ok then
        S.cld.cdUntil = now() + 60
        S.cld.msg, S.cld.msgCol = (type(res) == "table" and res.msg) or "Code sent!", colors.lime
        S.cld.focus = "code"
    else
        S.cld.msg, S.cld.msgCol = tostring(res), colors.red
    end
end

local function doCloudSubmit()
    if not NET.httpEnabled() then S.cld.msg, S.cld.msgCol = tr("cld_no_http"), colors.red return end
    local base = NET.cleanBaseUrl(S.cfg.cloudUrl)
    if base == "" then base = DEFAULT_API end

    if S.cld.tab == "login" then
        if S.cld.acc == "" or S.cld.pass == "" then
            S.cld.msg, S.cld.msgCol = tr("cld_need_all"), colors.red return
        end
        S.cld.msg, S.cld.msgCol = tr("cld_logging"), colors.yellow
        ctx.redraw()
        local ok, _, data = NET.httpPostJson(base .. "/auth/login", { account = S.cld.acc, password = S.cld.pass })
        if ok and type(data) == "table" and data.token then
            finishCloudAuth(data)
        else
            S.cld.msg, S.cld.msgCol = tostring(data), colors.red
        end
    elseif S.cld.tab == "reg" then
        if S.cld.user == "" or S.cld.email == "" or S.cld.code == "" or S.cld.pass == "" or S.cld.pass2 == "" then
            S.cld.msg, S.cld.msgCol = tr("cld_need_all"), colors.red return
        end
        if #S.cld.pass < 6 then
            S.cld.msg, S.cld.msgCol = tr("cld_pass_short"), colors.red return
        end
        if S.cld.pass ~= S.cld.pass2 then
            S.cld.pass2 = ""
            S.cld.focus = "pass2"
            S.cld.msg, S.cld.msgCol = tr("cld_pass_mis"), colors.red return
        end
        S.cld.msg, S.cld.msgCol = tr("cld_regging"), colors.yellow
        ctx.redraw()
        local ok, _, data = NET.httpPostJson(base .. "/auth/register", {
            username = S.cld.user, email = S.cld.email, code = S.cld.code, password = S.cld.pass
        })
        if ok and type(data) == "table" and data.token then
            finishCloudAuth(data)
        else
            S.cld.msg, S.cld.msgCol = tostring(data), colors.red
        end
    else
        if S.cld.email == "" or S.cld.code == "" or S.cld.pass == "" or S.cld.pass2 == "" then
            S.cld.msg, S.cld.msgCol = tr("cld_need_all"), colors.red return
        end
        if #S.cld.pass < 6 then
            S.cld.msg, S.cld.msgCol = tr("cld_pass_short"), colors.red return
        end
        if S.cld.pass ~= S.cld.pass2 then
            S.cld.pass2 = ""
            S.cld.focus = "pass2"
            S.cld.msg, S.cld.msgCol = tr("cld_pass_mis"), colors.red return
        end
        S.cld.msg, S.cld.msgCol = tr("cld_resetting"), colors.yellow
        ctx.redraw()
        local ok, _, data = NET.httpPostJson(base .. "/auth/reset-password", {
            email = S.cld.email, code = S.cld.code, password = S.cld.pass
        })
        if ok then
            S.cld.acc = S.cld.email
            S.cld.pass, S.cld.pass2, S.cld.code = "", "", ""
            S.cld.tab, S.cld.focus = "login", "pass"
            S.cld.msg, S.cld.msgCol = tr("cld_reset_ok"), colors.lime
        else
            S.cld.msg, S.cld.msgCol = tostring(data), colors.red
        end
    end
end

local function renderProbe()
    local b, w, h = UI.buf, UI.w, UI.h
    local ps = S.probe.state

    if ps == "scanning" then
        UI.header(ctx, tr("loc_probe_t"), colors.blue, colors.white, true)
        b.setCursorPos(2, 5) b.setTextColor(colors.cyan) b.write(UI.clip(tr("loc_probing"), w - 2))
        local rem = math.max(0, S.probe.deadline - now())
        UI.bar(2, 7, w - 2, math.max(0, 1 - rem / 2.2), colors.lime)
        UI.btn(2, 11, UI.center(tr("loc_skip_btn"), w - 2), colors.gray, colors.white, "probe_skip", nil)
    elseif ps == "found" and S.probe.node then
        UI.header(ctx, tr("loc_found_t"), colors.lime, colors.black, true)
        local nd = S.probe.node
        b.setCursorPos(2, 3) b.setTextColor(colors.yellow) b.write(UI.clip(tr("loc_srv") .. tostring(nd.serverName or "?"), w - 2))
        b.setCursorPos(2, 5) b.setTextColor(colors.cyan)   b.write(UI.clip(tr("loc_adm") .. tostring(nd.adminMcId or "?"), w - 2))
        b.setCursorPos(2, 7) b.setTextColor(colors.gray)   b.write(UI.clip("Node: " .. tostring(nd.nodeId or "?"), w - 2))

        if DEV.type == "tablet" then
            local bw = math.min(44, w - 4)
            local bx = math.floor((w - bw) / 2) + 1
            UI.bigBtn(bx, 9,  bw, 3, tr("tab_loc_bind"), colors.lime, colors.black, "probe_bind", nil)
            UI.bigBtn(bx, 13, bw, 3, tr("loc_skip_btn"), colors.gray, colors.white, "probe_skip", nil)
        else
            UI.btn(2, 10, UI.center(tr("loc_bind_btn"), w - 2), colors.lime, colors.black, "probe_bind", nil)
            UI.btn(2, 13, UI.center(tr("loc_skip_btn"), w - 2), colors.gray, colors.white, "probe_skip", nil)
        end
    else
        local isRej = (ps == "rejected")
        UI.header(ctx, tr(isRej and "wait_rev" or "wait_app"), isRej and colors.red or colors.orange, isRej and colors.white or colors.black, true)
        b.setCursorPos(2, 3) b.setTextColor(colors.cyan) b.write(UI.clip(tr("owner_lbl") .. (S.auth.owner or "?"), w - 2))
        local adm = S.auth.adminMcId or (S.probe.node and S.probe.node.adminMcId) or "Admin"
        if isRej then
            b.setCursorPos(2, 5) b.setTextColor(colors.red) b.write(UI.clip(tr("wait_rej1"), w - 2))
            b.setCursorPos(2, 6) b.write(UI.clip(adm, w - 2))
        else
            b.setCursorPos(2, 5) b.setTextColor(colors.yellow) b.write(UI.clip(tr("wait_p1"), w - 2))
            b.setCursorPos(2, 6) b.setTextColor(colors.lime)   b.write(UI.clip(adm, w - 2))
            b.setCursorPos(2, 7) b.setTextColor(colors.white)  b.write(UI.clip(tr("wait_p2"), w - 2))
        end
        UI.btn(2, 10, UI.center(tr("loc_use_cloud"), w - 2), colors.cyan, colors.black, "probe_skip", nil)
        UI.btn(2, 13, UI.center(tr("chg_own_btn"), w - 2),   colors.blue, colors.white, "sys_re_setup", nil)
    end

    UI.footerBar(colors.gray)
    b.setCursorPos(1, h) b.setBackgroundColor(colors.gray) b.setTextColor(colors.lightGray)
    b.write(UI.center("=== STEALTH OS v11.4 ===", w))
    b.setBackgroundColor(colors.black)
end

local function renderLangSetup()
    local b, w, h = UI.buf, UI.w, UI.h
    UI.header(ctx, tr("lang_title"), colors.gray, colors.white, false)
    UI.card(2, 2, w - 2, 3, colors.cyan, colors.gray)
    b.setBackgroundColor(colors.gray)
    b.setCursorPos(4, 3) b.setTextColor(colors.white) b.write(UI.clip("STEALTH OS", w - 5))
    b.setCursorPos(4, 4) b.setTextColor(colors.lightGray) b.write(UI.clip("Select Language / 选择语言", w - 5))
    b.setBackgroundColor(colors.black)

    local bw = math.min(40, w - 4)
    local bx = math.floor((w - bw) / 2) + 1
    if DEV.type == "tablet" and h >= 20 then
        local bh = (h >= 22) and 3 or 2
        local step = bh + 1
        for i, lg in ipairs(LANG.LIST) do
            local y = 6 + (i - 1) * step
            UI.bigBtn(bx, y, bw, bh, lg.name, lg.col, colors.black, "sys_pick_lang", lg.id)
        end
    else
        for i, lg in ipairs(LANG.LIST) do
            local y = 7 + (i - 1) * 3
            UI.btn(bx, y, UI.center(lg.name, bw), lg.col, colors.black, "sys_pick_lang", lg.id)
        end
    end
    if w >= 34 then
        b.setCursorPos(1, 16) b.setTextColor(colors.cyan)
        b.write(UI.center("Present By Bingkler（冰可乐 敬献）", w))
    else
        b.setCursorPos(1, 16) b.setTextColor(colors.cyan)
        b.write(UI.center("Present By Bingkler", w))
        b.setCursorPos(1, 17) b.setTextColor(colors.yellow)
        b.write(UI.center("冰可乐 敬献", w))
    end
    UI.footerBar(colors.gray)
    b.setCursorPos(1, h) b.setBackgroundColor(colors.gray) b.setTextColor(colors.lightGray)
    b.write(UI.center("Stealth OS v11.4 #" .. os.getComputerID(), w))
    b.setBackgroundColor(colors.black)
end

local function renderOwnerSetup()
    local isChg = (S.ownerMode == "change")
    local b, w, h = UI.buf, UI.w, UI.h
    UI.header(ctx, tr(isChg and "new_own_title" or "setup_title"), colors.blue, colors.white, true)
    b.setCursorPos(2, 2) b.setTextColor(colors.lightGray) b.write(UI.clip(tr("own_hint"), w - 2))

    local boxW = w - 2
    local boxTxt = UI.clip(" " .. S.ownerInput .. "_", boxW)
    b.setCursorPos(2, 3) b.setBackgroundColor(colors.gray) b.setTextColor(colors.white)
    b.write(boxTxt .. string.rep(" ", math.max(0, boxW - UI.ulen(boxTxt))))
    b.setBackgroundColor(colors.black)

    local clrLbl = " " .. tr("clr") .. " "
    local cw = UI.ulen(clrLbl)
    UI.btn(2, 5, clrLbl, colors.orange, colors.black, "sys_own_clr", nil)
    UI.btn(3 + cw, 5, UI.center(tr("own_submit"), w - cw - 3), colors.lime, colors.black, "sys_own_submit", nil)

    b.setCursorPos(2, 7) b.setTextColor(S.ownerMsgCol or colors.lightGray) b.write(UI.clip(S.ownerMsg or "", w - 2))
    b.setCursorPos(2, 8) b.setTextColor(colors.cyan) b.write(UI.clip(tr("own_online"), w - 2))
    for i = 1, math.min(9, #S.playerChoices) do
        local nm, y = S.playerChoices[i], 8 + i
        b.setCursorPos(2, y) b.setTextColor(colors.lime) b.write("> ")
        b.setTextColor(colors.white) b.write(UI.clip(nm, w - 4))
        UI.addHit(1, w, y, y, "sys_own_pick", nm)
    end

    UI.footerBar(colors.gray)
    UI.btn(1, h, " " .. tr("back") .. " ", colors.red, colors.white, "sys_own_back", nil)
    local idTxt = string.format("ID:#%d", os.getComputerID())
    b.setCursorPos(w - #idTxt, h) b.setBackgroundColor(colors.gray) b.setTextColor(colors.white) b.write(idTxt)
    b.setBackgroundColor(colors.black)
end

local function renderPin()
    local b, w, h = UI.buf, UI.w, UI.h
    local otp = isOtp(S.pinMode)
    local maxLen = otp and 8 or 6
    local canBack = (S.pinMode ~= "boot" and S.pinMode ~= "set1" and S.pinMode ~= "set2")
    local showLock = (S.pinMode ~= "boot" and S.pinMode ~= "set1" and S.pinMode ~= "set2" and S.pinMode ~= "otp_reg")

    local hdr, bg, fg
    if S.pinMode == "boot" then hdr, bg, fg = tr("pin_locked"), colors.red, colors.white
    elseif S.pinMode == "set1" or S.pinMode == "set2" then hdr, bg, fg = tr("pin_set_t"), colors.cyan, colors.black
    elseif S.pinMode == "app" then
        local app = AM.get(S.pendingApp)
        local nm = (app and app.title) and app.title(ctx) or tostring(S.pendingApp or "")
        hdr, bg, fg = tr("pin_unlock") .. nm, colors.blue, colors.white
    elseif otp then hdr, bg, fg = tr("pin_otp"), colors.purple, colors.white
    elseif S.pinMode == "own_pin" then hdr, bg, fg = tr("pin_ver_t"), colors.orange, colors.black
    else hdr, bg, fg = tr("pin_chg_t"), colors.cyan, colors.black end
    UI.header(ctx, hdr, bg, fg, showLock)

    b.setCursorPos(1, 2)
    if otp then
        local rem = math.max(0, math.ceil(S.otpExpires - now()))
        b.setTextColor(rem > 10 and colors.yellow or colors.red)
        b.write(UI.center(rem > 0 and tr("otp_rem", rem) or tr("otp_exp"), w))
    else
        b.setTextColor(S.pinMsgCol or colors.lightGray)
        b.write(UI.center(S.pinMsg or tr("pin_enter"), w))
    end

    UI.card(2, 3, w - 2, 3, otp and colors.purple or colors.cyan, colors.gray)
    local slots = {}
    for i = 1, maxLen do
        if otp then
            slots[i] = (i <= #S.pinInput) and ("[" .. S.pinInput:sub(i, i) .. "]") or "[_]"
        else
            slots[i] = (i <= #S.pinInput) and "●" or "○"
        end
    end
    b.setBackgroundColor(colors.gray)
    b.setCursorPos(3, 4) b.setTextColor(#S.pinInput > 0 and colors.yellow or colors.lightGray)
    b.write(UI.center(table.concat(slots, otp and "" or "  "), w - 4))
    b.setBackgroundColor(colors.black)

    if otp then
        b.setCursorPos(1, 6) b.setTextColor(S.pinMsgCol or colors.lightGray)
        b.write(UI.center(S.pinMsg or "", w))
    end

    local pad = {
        { { "1", "d", "1" }, { "2", "d", "2" }, { "3", "d", "3" } },
        { { "4", "d", "4" }, { "5", "d", "5" }, { "6", "d", "6" } },
        { { "7", "d", "7" }, { "8", "d", "8" }, { "9", "d", "9" } },
        { { tr("clr"), "clr", nil }, { "0", "d", "0" }, { "<-", "del", nil } }
    }
    if DEV.type == "tablet" and w >= 36 then
        local bw = math.min(36, w - 4)
        local kw = math.floor((bw - 4) / 3)
        local totW = kw * 3 + 4
        local sx = math.floor((w - totW) / 2) + 1
        local kh = (h >= 24) and 2 or 1
        local stepY = kh + 1
        local startY = 7
        for rIdx, row in ipairs(pad) do
            local ky = startY + (rIdx - 1) * stepY
            for cIdx, kItem in ipairs(row) do
                local kx = sx + (cIdx - 1) * (kw + 2)
                local bg = (kItem[2] == "clr") and colors.orange or ((kItem[2] == "del") and colors.red or colors.gray)
                local fg = (bg == colors.orange) and colors.black or colors.white
                UI.bigBtn(kx, ky, kw, kh, kItem[1], bg, fg, "sys_pin_" .. kItem[2], kItem[3])
            end
        end
        local subY = startY + 4 * stepY
        if otp and subY <= h - 2 then
            UI.bigBtn(sx, subY, totW, math.min(2, h - subY - 1), tr("otp_resend"), colors.blue, colors.white, "sys_otp_resend", nil)
        elseif S.pinMode == "set1" and subY <= h - 2 then
            UI.bigBtn(sx, subY, totW, math.min(2, h - subY - 1), tr("tab_skip_pin"), colors.brown, colors.white, "tab_skip_pin", nil)
        end
    else
        local kw = 5
        local sx = math.floor((w - (kw * 3 + 4)) / 2) + 1
        local startY = otp and 8 or 7
        for rIdx, row in ipairs(pad) do
            local ky = startY + (rIdx - 1) * 2
            for cIdx, kItem in ipairs(row) do
                local kx = sx + (cIdx - 1) * (kw + 2)
                local bg = (kItem[2] == "clr") and colors.orange or ((kItem[2] == "del") and colors.red or colors.gray)
                local fg = (bg == colors.orange) and colors.black or colors.white
                UI.btn(kx, ky, UI.center(kItem[1], kw), bg, fg, "sys_pin_" .. kItem[2], kItem[3])
            end
        end
        if otp then
            UI.btn(sx, 16, UI.center(tr("otp_resend"), kw * 3 + 4), colors.blue, colors.white, "sys_otp_resend", nil)
        end
    end

    UI.footerBar(colors.gray)
    if canBack then
        UI.btn(1, h, " " .. tr("back") .. " ", colors.red, colors.white, "sys_pin_back", nil)
    else
        b.setCursorPos(1, h) b.setBackgroundColor(colors.gray) b.setTextColor(colors.lightGray)
        b.write(UI.center(tr("set_cloud_acc") .. tostring(S.cfg.cloudUser or "?"), w))
        b.setBackgroundColor(colors.black)
    end
end

local function renderTabletDesktop()
    local b, w, h = UI.buf, UI.w, UI.h
    local isLocal = (S.auth.status == "active")
    local sigOk, _, sigLv, rttMs = NET.sigInfo()
    local edit = (S.deskEdit == true)

    local hdrTxt = edit and tr("sort_title") or ((isLocal and sigOk) and (" " .. clockStr(S.desktopInfo.daytime) .. "  TABLET OS") or " STEALTH OS TABLET")
    UI.header(ctx, hdrTxt, edit and colors.orange or colors.gray, edit and colors.black or colors.white, not edit)

    local deskApps = AM.getDesktopApps(ctx)
    local sideW = math.max(14, math.min(22, math.floor(w * 0.30)))
    local leftW = w - sideW - 3
    local cols = (leftW >= 42) and 4 or ((leftW >= 30) and 3 or 2)
    local rowsVis = math.max(2, math.min(4, math.floor((h - 6) / 4)))
    local perPage = cols * rowsVis
    local totPages = math.max(1, math.ceil(#deskApps / perPage))
    if S.deskPage > totPages then S.deskPage = totPages end
    if S.deskPage < 1 then S.deskPage = 1 end

    local selIdx, selApp = nil, nil
    if edit and S.deskEditSel then
        for idx, a in ipairs(deskApps) do
            if a.id == S.deskEditSel then selIdx, selApp = idx, a break end
        end
        if not selIdx then S.deskEditSel = nil end
    end

    local gapX = 1
    local tw = math.floor((leftW - gapX * (cols - 1)) / cols)
    local startIdx = (S.deskPage - 1) * perPage + 1
    local endIdx = math.min(#deskApps, startIdx + perPage - 1)

    for i = startIdx, endIdx do
        local app = deskApps[i]
        local localIdx = i - startIdx
        local row, col = math.floor(localIdx / cols), localIdx % cols
        local tx, ty = 2 + col * (tw + gapX), 3 + row * 4

        local allowed = AM.canAccess(ctx, app)
        local locked = (S.cfg.locks[app.id] == true)
        local ic = app.icon or {}
        local isSel = edit and (S.deskEditSel == app.id)

        local bg, icFg, ttFg, sbFg
        if isSel then
            bg, icFg, ttFg, sbFg = colors.yellow, colors.black, colors.black, colors.red
        else
            bg   = allowed and (ic.bg or colors.blue) or colors.gray
            icFg = allowed and (ic.iconFg or colors.white) or colors.lightGray
            ttFg = allowed and (ic.titleFg or colors.white) or colors.lightGray
            sbFg = allowed and (ic.subFg or colors.lightGray) or colors.lightGray
        end

        local okT, titleStr = pcall(app.title, ctx)
        local okS, subStr = pcall(app.subtitle or function() return "" end, ctx)
        titleStr = (okT and titleStr) or app.id
        subStr = (okS and subStr) or ""

        local badgeTxt, badgeCol = nil, nil
        if edit then
            if isSel then badgeTxt, badgeCol = tr("sort_sel_badge"), colors.red
            else badgeTxt, badgeCol = "#" .. tostring(i), colors.yellow end
        else
            if not allowed then
                badgeTxt, badgeCol = (app.localOnly and not isLocal) and tr("loc_no_node") or tr("disabled"), colors.black
            elseif locked then
                badgeTxt, badgeCol = tr("locked"), colors.yellow
            elseif app.id == "store" and (UPD.appUpdateCount or 0) > 0 then
                badgeTxt, badgeCol = tr("upd_badge_app", UPD.appUpdateCount), colors.yellow
            elseif app.id == "setting" and UPD.osUpdate ~= nil then
                badgeTxt, badgeCol = tr("upd_badge_os"), colors.yellow
            elseif type(app.badge) == "function" then
                local okB, bTxt, bCol = pcall(app.badge, ctx)
                if okB and type(bTxt) == "string" and bTxt ~= "" then badgeTxt, badgeCol = bTxt, bCol or colors.yellow end
            end
        end

        UI.smallTile(tx, ty, tw, bg, icFg, ttFg, sbFg, ic.glyph or "[*]", titleStr, subStr, badgeTxt, badgeCol,
            edit and "sys_sort_pick" or "sys_open_app", app.id)
    end

    local sx = w - sideW
    UI.card(sx, 3, sideW, 3, colors.cyan, colors.gray)
    b.setBackgroundColor(colors.gray)
    local okT, realTm = pcall(os.date, "%H:%M")
    b.setCursorPos(sx + 2, 3) b.setTextColor(colors.yellow) b.write(UI.clip((okT and realTm or "--:--") .. " TAB#" .. os.getComputerID(), sideW - 3))
    b.setCursorPos(sx + 2, 4) b.setTextColor(colors.white)  b.write(UI.clip(tostring(S.cfg.cloudUser or "?"), sideW - 3))
    b.setCursorPos(sx + 2, 5) b.setTextColor(colors.cyan)   b.write(UI.clip(tr("tab_paired_lbl", S.cfg.pairedPocketCid or 0), sideW - 3))
    b.setBackgroundColor(colors.black)

    local nodeCol = isLocal and (sigOk and colors.lime or colors.orange) or colors.blue
    UI.card(sx, 7, sideW, 3, nodeCol, colors.gray)
    b.setBackgroundColor(colors.gray)
    b.setCursorPos(sx + 2, 7) b.setTextColor(colors.lightGray) b.write(UI.clip(tr("set_node_stat"), sideW - 3))
    b.setCursorPos(sx + 2, 8)
    if isLocal then
        b.setTextColor(sigOk and colors.lime or colors.orange)
        b.write(UI.clip(tostring(S.auth.serverName or S.cfg.localServerName or "OK"), sideW - 3))
        b.setCursorPos(sx + 2, 9) b.setTextColor(colors.cyan)
        b.write(UI.clip((sigOk and rttMs) and (tostring(rttMs) .. "ms") or tr("loc_reconn"), sideW - 3))
    else
        b.setTextColor(colors.cyan) b.write(UI.clip(tr("loc_cloud_mode"), sideW - 3))
        b.setCursorPos(sx + 2, 9) b.setTextColor(colors.lightGray) b.write(UI.clip("Tap to bind >", sideW - 3))
    end
    b.setBackgroundColor(colors.black)
    UI.addHit(sx, sx + sideW - 1, 7, 9, "sys_open_node_card", nil)

    local lpApp = AM.get("link_pocket")
    local liveOn, liveCid = false, nil
    if lpApp and type(lpApp.isLivePaired) == "function" then
        local okL, on, cid = pcall(lpApp.isLivePaired)
        if okL then liveOn, liveCid = on, cid end
    end
    UI.card(sx, 11, sideW, 3, liveOn and colors.lime or colors.purple, colors.gray)
    b.setBackgroundColor(colors.gray)
    b.setCursorPos(sx + 2, 11) b.setTextColor(liveOn and colors.lime or colors.lightGray)
    b.write(UI.clip(tr(liveOn and "tab_live_on" or "tab_live_off"), sideW - 3))
    b.setCursorPos(sx + 2, 12) b.setTextColor(colors.white)
    b.write(UI.clip(liveOn and ("Phone #" .. tostring(liveCid or "?")) or (lpApp and "Link Pocket >" or "Get in Store"), sideW - 3))
    b.setCursorPos(sx + 2, 13) b.setTextColor(colors.lightGray)
    b.write(UI.clip(UI.monSide and ("Mon:" .. UI.monSide) or "Screen:Built-in", sideW - 3))
    b.setBackgroundColor(colors.black)
    UI.addHit(sx, sx + sideW - 1, 11, 13, "sys_open_app", lpApp and "link_pocket" or "store")

    local msgY = h - 3
    if edit and selApp and selIdx then
        UI.card(2, msgY, leftW, 1, colors.orange, colors.gray)
        local pl, nl = " < ", " > "
        UI.btn(4, msgY, pl, selIdx > 1 and colors.lightBlue or colors.black, selIdx > 1 and colors.black or colors.gray, "sys_sort_mv", -1)
        UI.btn(8, msgY, nl, selIdx < #deskApps and colors.lightBlue or colors.black, selIdx < #deskApps and colors.black or colors.gray, "sys_sort_mv", 1)
        UI.btn(12, msgY, " " .. tr("sort_mv_top") .. " ", selIdx > 1 and colors.lime or colors.black, selIdx > 1 and colors.black or colors.gray, "sys_sort_top", nil)
    elseif S.deskMsg and now() <= S.deskMsgUntil then
        b.setCursorPos(2, msgY) b.setTextColor(colors.yellow) b.write(UI.clip(S.deskMsg, leftW))
    end

    if totPages > 1 then
        local py = h - 2
        UI.btn(2, py, " < ", S.deskPage > 1 and colors.lightBlue or colors.gray, S.deskPage > 1 and colors.black or colors.lightGray, "sys_desk_prev", nil)
        UI.btn(2 + leftW - 3, py, " > ", S.deskPage < totPages and colors.lightBlue or colors.gray, S.deskPage < totPages and colors.black or colors.lightGray, "sys_desk_next", nil)
        local pg = string.format("%d/%d", S.deskPage, totPages)
        b.setCursorPos(2 + math.floor((leftW - #pg) / 2), py) b.setTextColor(colors.cyan) b.write(pg)
    end

    UI.footerBar(colors.gray)
    if edit then
        local rl, dl = " " .. tr("sort_reset") .. " ", " " .. tr("sort_done") .. " "
        UI.btn(1, h, rl, colors.orange, colors.black, "sys_sort_reset", nil)
        UI.btn(w - UI.ulen(dl) + 1, h, dl, colors.lime, colors.black, "sys_sort_done", nil)
    else
        local sl = " " .. tr("desk_sort_btn") .. " "
        local sw = UI.ulen(sl)
        b.setCursorPos(2, h) b.setBackgroundColor(colors.gray) b.setTextColor(colors.lightGray)
        b.write(UI.clip("STEALTH OS TABLET v11.4.2", w - sw - 2))
        UI.btn(w - sw + 1, h, sl, colors.blue, colors.white, "sys_sort_enter", nil)
    end
    b.setBackgroundColor(colors.black)
end

local function renderDesktop()
    if DEV.type == "tablet" and UI.w >= 36 then
        renderTabletDesktop()
        return
    end
    local b, w, h = UI.buf, UI.w, UI.h
    local sigOk = NET.sigInfo()
    local isLocal = (S.auth.status == "active")
    local edit = (S.deskEdit == true)

    if edit then
        UI.header(ctx, tr("sort_title"), colors.orange, colors.black, false)
    else
        local clk = (isLocal and sigOk) and clockStr(S.desktopInfo.daytime) or "CLOUD"
        UI.header(ctx, " " .. clk .. " STEALTH OS", colors.gray, colors.white, true)
    end

    local deskApps = AM.getDesktopApps(ctx)
    local perPage = 6
    local totPages = math.max(1, math.ceil(#deskApps / perPage))
    if S.deskPage > totPages then S.deskPage = totPages end
    if S.deskPage < 1 then S.deskPage = 1 end

    local selIdx, selApp = nil, nil
    if edit and S.deskEditSel then
        for idx, a in ipairs(deskApps) do
            if a.id == S.deskEditSel then selIdx, selApp = idx, a break end
        end
        if not selIdx then S.deskEditSel = nil end
    end

    local tw = math.floor((w - 4) / 2)
    local startIdx = (S.deskPage - 1) * perPage + 1
    local endIdx = math.min(#deskApps, startIdx + perPage - 1)

    for i = startIdx, endIdx do
        local app = deskApps[i]
        local localIdx = i - startIdx
        local row, col = math.floor(localIdx / 2), localIdx % 2
        local tx, ty = 2 + col * (tw + 2), 3 + row * 4

        local allowed = AM.canAccess(ctx, app)
        local locked = (S.cfg.locks[app.id] == true)
        local ic = app.icon or {}
        local isSel = edit and (S.deskEditSel == app.id)

        local bg, icFg, ttFg, sbFg
        if isSel then
            bg, icFg, ttFg, sbFg = colors.yellow, colors.black, colors.black, colors.red
        else
            bg   = allowed and (ic.bg or colors.blue) or colors.gray
            icFg = allowed and (ic.iconFg or colors.white) or colors.lightGray
            ttFg = allowed and (ic.titleFg or colors.white) or colors.lightGray
            sbFg = allowed and (ic.subFg or colors.lightGray) or colors.lightGray
        end

        local okT, titleStr = pcall(app.title, ctx)
        local okS, subStr = pcall(app.subtitle or function() return "" end, ctx)
        titleStr = (okT and titleStr) or app.id
        subStr = (okS and subStr) or ""

        local badgeTxt, badgeCol = nil, nil
        if edit then
            if isSel then
                badgeTxt, badgeCol = tr("sort_sel_badge"), colors.red
            else
                badgeTxt = "#" .. tostring(i)
                badgeCol = (bg == colors.orange or bg == colors.lime or bg == colors.yellow) and colors.black or colors.yellow
            end
        else
            if not allowed then
                badgeTxt = (app.localOnly and not isLocal) and tr("loc_no_node") or tr("disabled")
                badgeCol = colors.black
            elseif locked then
                badgeTxt = tr("locked")
                badgeCol = (bg == colors.orange or bg == colors.lime) and colors.red or colors.yellow
            elseif app.id == "store" and (UPD.appUpdateCount or 0) > 0 then
                badgeTxt = tr("upd_badge_app", UPD.appUpdateCount)
                badgeCol = colors.yellow
            elseif app.id == "setting" and UPD.osUpdate ~= nil then
                badgeTxt = tr("upd_badge_os")
                badgeCol = colors.yellow
            elseif type(app.badge) == "function" then
                local okB, bTxt, bCol = pcall(app.badge, ctx)
                if okB and type(bTxt) == "string" and bTxt ~= "" then
                    badgeTxt, badgeCol = bTxt, bCol or colors.yellow
                end
            end
        end

        UI.smallTile(tx, ty, tw, bg, icFg, ttFg, sbFg, ic.glyph or "[*]", titleStr, subStr, badgeTxt, badgeCol,
            edit and "sys_sort_pick" or "sys_open_app", app.id)
    end

    if edit then
        for r = 15, 16 do
            b.setCursorPos(2, r) b.setBackgroundColor(colors.orange) b.write(" ")
            b.setBackgroundColor(colors.gray) b.write(string.rep(" ", w - 3))
        end
        b.setBackgroundColor(colors.gray)
        if selApp and selIdx then
            local okT, tStr = pcall(selApp.title, ctx)
            b.setCursorPos(4, 15) b.setTextColor(colors.yellow)
            b.write(UI.clip(tr("sort_sel_lbl", (okT and tStr) or selApp.id, selIdx), w - 5))

            local canPrev = selIdx > 1
            local canNext = selIdx < #deskApps
            local pl, nl, tl = " " .. tr("sort_mv_prev") .. " ", " " .. tr("sort_mv_next") .. " ", " " .. tr("sort_mv_top") .. " "
            local pw, nw, tlw = UI.ulen(pl), UI.ulen(nl), UI.ulen(tl)
            local bx = 4
            UI.btn(bx, 16, pl, canPrev and colors.lightBlue or colors.black, canPrev and colors.black or colors.gray, "sys_sort_mv", -1)
            bx = bx + pw + 1
            UI.btn(bx, 16, nl, canNext and colors.lightBlue or colors.black, canNext and colors.black or colors.gray, "sys_sort_mv", 1)
            bx = bx + nw + 1
            if bx + tlw - 1 <= w - 1 then
                UI.btn(bx, 16, tl, canPrev and colors.lime or colors.black, canPrev and colors.black or colors.gray, "sys_sort_top", nil)
            end
        else
            b.setCursorPos(4, 15) b.setTextColor(colors.white)     b.write(UI.clip(tr("sort_pick_hint"), w - 5))
            b.setCursorPos(4, 16) b.setTextColor(colors.lightGray) b.write(UI.clip(tr("sort_tip"), w - 5))
        end
        b.setBackgroundColor(colors.black)
    else
        local cardBarCol = isLocal and (sigOk and colors.lime or colors.yellow) or colors.cyan
        for r = 15, 16 do
            b.setCursorPos(2, r) b.setBackgroundColor(cardBarCol) b.write(" ")
            b.setBackgroundColor(colors.gray) b.write(string.rep(" ", w - 3))
        end

        local pendingCnt = (isLocal and S.auth.isMaster and (S.desktopInfo.pendingCount or 0) or 0)
        local badgeRes = 0
        if pendingCnt > 0 then
            local bl = " " .. tr("req_badge", pendingCnt) .. " "
            badgeRes = UI.ulen(bl) + 1
            UI.btn(w - UI.ulen(bl), 15, bl, colors.yellow, colors.black, "sys_open_app", "devices")
        end
        b.setBackgroundColor(colors.gray)
        b.setCursorPos(4, 15) b.setTextColor(colors.lightGray) b.write(tr("set_cloud_acc"))
        b.setTextColor(colors.white)
        b.write(UI.clip(tostring(S.cfg.cloudUser or "?"), w - 4 - UI.ulen(tr("set_cloud_acc")) - badgeRes))

        local _, _, sigLv, rttMs = NET.sigInfo()
        b.setCursorPos(4, 16)
        if isLocal then
            local rttTxt = ""
            if sigOk and rttMs then rttTxt = string.format("%dms", rttMs)
            elseif not sigOk then rttTxt = tr("loc_reconn") end
            local rw = UI.ulen(rttTxt)
            local srvTxt = tr("set_node_stat") .. tostring(S.auth.serverName or S.cfg.localServerName or "OK") .. (S.auth.isMaster and " [M]" or "")
            b.setTextColor(sigOk and colors.lime or colors.orange)
            b.write(UI.clip(srvTxt, math.max(4, w - 5 - (rw > 0 and (rw + 1) or 0))))
            if rw > 0 then
                b.setCursorPos(w - rw, 16)
                b.setTextColor((not sigOk) and colors.orange or (sigLv >= 3 and colors.cyan or colors.yellow))
                b.write(rttTxt)
            end
        else
            b.setTextColor(colors.cyan)
            b.write(UI.clip(tr("set_node_stat") .. tr("loc_cloud_mode"), w - 5))
        end
        b.setBackgroundColor(colors.black)
        UI.addHit(2, w - 1 - badgeRes, 15, 16, "sys_open_node_card", nil)
    end

    if S.deskMsg and now() <= S.deskMsgUntil then
        b.setCursorPos(1, 17) b.setTextColor(colors.yellow) b.write(UI.center(S.deskMsg, w))
    elseif edit then
        b.setCursorPos(1, 17) b.setTextColor(colors.orange) b.write(UI.center(tr("sort_tip"), w))
    end

    if totPages > 1 then
        UI.btn(2, 18, " < ", S.deskPage > 1 and colors.lightBlue or colors.gray, S.deskPage > 1 and colors.black or colors.lightGray, "sys_desk_prev", nil)
        UI.btn(w - 3, 18, " > ", S.deskPage < totPages and colors.lightBlue or colors.gray, S.deskPage < totPages and colors.black or colors.lightGray, "sys_desk_next", nil)
        if totPages <= 6 then
            local dotW = totPages * 2 - 1
            local dx = math.floor((w - dotW) / 2) + 1
            for p = 1, totPages do
                b.setCursorPos(dx + (p - 1) * 2, 18)
                b.setTextColor(p == S.deskPage and colors.cyan or colors.brown)
                b.write(p == S.deskPage and "●" or "○")
            end
        else
            local pg = string.format("%d/%d", S.deskPage, totPages)
            b.setCursorPos(math.floor((w - #pg) / 2) + 1, 18) b.setTextColor(colors.white) b.write(pg)
        end
    end

    UI.footerBar(colors.gray)
    if edit then
        local rl = " " .. tr("sort_reset") .. " "
        local dl = " " .. tr("sort_done") .. " "
        UI.btn(1, h, rl, colors.orange, colors.black, "sys_sort_reset", nil)
        UI.btn(w - UI.ulen(dl) + 1, h, dl, colors.lime, colors.black, "sys_sort_done", nil)
    else
        local sl = " " .. tr("desk_sort_btn") .. " "
        local sw = UI.ulen(sl)
        b.setCursorPos(2, h) b.setBackgroundColor(colors.gray) b.setTextColor(colors.lightGray)
        b.write(UI.clip("STEALTH OS v11.4.2", w - sw - 2))
        UI.btn(w - sw + 1, h, sl, colors.blue, colors.white, "sys_sort_enter", nil)
    end
    b.setBackgroundColor(colors.black)
end

local WALL_STEPS = { "tl", "tr", "bl", "br", "primary" }

local function paintWallWizardMonitors()
    local wz = S.wallWiz
    if not wz or DEV.type ~= "tablet" then return end
    local stepKey = WALL_STEPS[wz.step] or "tl"
    local stepPrompt = tr("wall_step_" .. stepKey)
    local assignedMap = {}
    for _, q in ipairs({ "tl", "tr", "bl", "br" }) do
        if wz.picks[q] then assignedMap[wz.picks[q]] = q end
    end

    UI.ignoreResizeUntil = now() + 1.0
    for _, item in ipairs(UI.listColorMonitors()) do
        if item.side ~= UI.monSide or wz.step <= 5 then
            local m = item.mon
            local q = assignedMap[item.side]
            pcall(function()
                if m.setTextScale then m.setTextScale(1.5) end
                local mw, mh = m.getSize()
                if mw < 24 then m.setTextScale(1.0) mw, mh = m.getSize() end
                if m.setCursorBlink then m.setCursorBlink(false) end
                local bg, fg, bigTxt, subTxt
                if stepKey == "primary" then
                    if q then
                        bg, fg = colors.orange, colors.black
                        bigTxt = "[ " .. tr("wall_q_" .. q) .. " ]"
                        subTxt = stepPrompt
                    else
                        bg, fg = colors.gray, colors.lightGray
                        bigTxt = item.side
                        subTxt = "---"
                    end
                else
                    if q then
                        bg, fg = colors.green, colors.white
                        bigTxt = "[ " .. tr("wall_q_" .. q) .. " ]"
                        subTxt = item.side
                    else
                        bg, fg = colors.blue, colors.white
                        bigTxt = stepPrompt
                        subTxt = "(" .. item.side .. ")"
                    end
                end
                m.setBackgroundColor(bg)
                m.setTextColor(fg)
                m.clear()
                local cy = math.max(2, math.floor(mh / 2))
                m.setCursorPos(1, cy - 1) m.write(UI.center(bigTxt, mw))
                m.setCursorPos(1, cy + 1) m.write(UI.center(subTxt, mw))
                if wz.msg ~= "" and mh >= 8 then
                    m.setCursorPos(1, mh - 1) m.setTextColor(colors.yellow) m.write(UI.center(wz.msg, mw))
                end
            end)
        end
    end
    term.setBackgroundColor(colors.black)
    term.clear()
    term.setCursorPos(2, 2) term.setTextColor(colors.cyan)   term.write("STEALTH OS 2x2 WALL WIZARD")
    term.setCursorPos(2, 4) term.setTextColor(colors.yellow) term.write(stepPrompt)
    term.setCursorPos(2, 6) term.setTextColor(colors.white)  term.write("Monitors found: " .. tostring(#UI.listColorMonitors()))
    term.setCursorPos(2, 8) term.setTextColor(colors.lightGray) term.write("Tap the target monitor directly, or press [ESC] to cancel.")
end

local function startWallWizard()
    if DEV.type ~= "tablet" then return end
    if UI.wallActive then UI.exitWallMode() end
    local mons = UI.listColorMonitors()
    if #mons < 4 then
        SFX.play("error")
        S.deskMsg, S.deskMsgUntil = tr("wall_need4", #mons), now() + 5.0
        return
    end
    closeCurrentApp()
    S.wallWiz = { step = 1, picks = {}, msg = "" }
    SFX.play("open")
    paintWallWizardMonitors()
end

local function cancelWallWizard()
    S.wallWiz = nil
    UI.setupDisplay(S.cfg.displayPref, S.cfg.scalePref)
    UI.standbySecondaryMonitors()
end

local function clearWallConfig()
    S.cfg.wall = nil
    saveCfg()
    UI.setWallConfig(nil)
    if UI.wallActive then UI.exitWallMode()
    else UI.setupDisplay(S.cfg.displayPref, S.cfg.scalePref) end
    S.deskMsg, S.deskMsgUntil = tr("wall_cleared"), now() + 4.0
end

local function handleWallWizardTouch(side)
    local wz = S.wallWiz
    if not wz then return end
    local stepKey = WALL_STEPS[wz.step]
    if not stepKey then cancelWallWizard() return end

    if stepKey == "primary" then
        local foundQ = nil
        for _, q in ipairs({ "tl", "tr", "bl", "br" }) do
            if wz.picks[q] == side then foundQ = q break end
        end
        if not foundQ then
            SFX.play("error")
            wz.msg = tr("wall_step_pri")
            paintWallWizardMonitors()
            return
        end
        S.cfg.wall = {
            tl = wz.picks.tl, tr = wz.picks.tr,
            bl = wz.picks.bl, br = wz.picks.br,
            primary = foundQ
        }
        saveCfg()
        S.wallWiz = nil
        UI.setWallConfig(S.cfg.wall)
        UI.setupDisplay(S.cfg.displayPref, S.cfg.scalePref)
        UI.standbySecondaryMonitors()
        SFX.play("unlock")
        S.deskMsg, S.deskMsgUntil = tr("wall_done_toast"), now() + 5.0
        render()
        return
    end

    for _, q in ipairs({ "tl", "tr", "bl", "br" }) do
        if wz.picks[q] == side then
            SFX.play("error")
            wz.msg = tr("wall_dup")
            paintWallWizardMonitors()
            return
        end
    end

    wz.picks[stepKey] = side
    wz.msg = ""
    SFX.play("pin", wz.step * 2)
    wz.step = wz.step + 1
    paintWallWizardMonitors()
end

local function renderCrash()
    local b, w, h = UI.buf, UI.w, UI.h
    UI.header(ctx, " APP ERROR", colors.red, colors.white, true)
    b.setCursorPos(2, 3) b.setTextColor(colors.yellow) b.write(tr("err_app_crash") .. tostring(S.appCrash.id))
    local ls = {}
    UI.pushWrapped(ls, "", tostring(S.appCrash.err), colors.white, w - 2)
    for i = 1, math.min(9, #ls) do b.setCursorPos(2, 4 + i) b.setTextColor(ls[i].color) b.write(UI.clip(ls[i].text, w - 2)) end
    UI.btn(2, h - 3, UI.center(tr("err_reload_app"), w - 2), colors.orange, colors.black, "sys_crash_reload", nil)
    UI.footerBar(colors.gray)
    UI.btn(1, h, " " .. tr("home") .. " ", colors.red, colors.white, "sys_go_home", nil)
end

render = function()
    if S.wallWiz then
        paintWallWizardMonitors()
        return
    end
    UI.beginFrame()
    if S.setupLang then renderLangSetup()
    elseif DEV.type == "tablet" and (not S.cfg.cloudActivated or not S.cfg.tabletBound) then renderTablet2FA()
    elseif not S.cfg.cloudActivated then renderCloudAuth()
    elseif S.pinMode ~= nil then renderPin()
    elseif S.ownerMode ~= nil then renderOwnerSetup()
    elseif S.probe.state ~= nil then renderProbe()
    elseif S.appCrash then renderCrash()
    elseif S.activeAppId then
        local app = AM.get(S.activeAppId)
        if not app then
            S.activeAppId = nil
            renderDesktop()
        else
            local ok, err = pcall(app.render, ctx)
            if not ok then
                S.appCrash = { id = S.activeAppId, err = tostring(err) }
                UI.beginFrame()
                renderCrash()
            end
        end
    else
        renderDesktop()
    end
    if DEV.type == "tablet" and VKB.isOpen() then VKB.render(ctx) end
    UI.endFrame()
end

local function submitDigit(d)
    if not S.pinMode then return end
    local maxLen = isOtp(S.pinMode) and 8 or 6
    if #S.pinInput >= maxLen then return end
    S.pinInput = S.pinInput .. d
    SFX.play("pin", tonumber(d) or 0)
    if #S.pinInput < maxLen then return end

    local code, m = S.pinInput, S.pinMode
    S.pinInput = ""

    if m == "boot" then
        if code == S.cfg.pin then
            S.pinMode = nil
            SFX.play("unlock")
            if not S.cfg.localPrompted then startLocalProbe(false) else syncMode() end
        else SFX.play("error") S.pinMsg, S.pinMsgCol = tr("pin_wrong"), colors.red end
    elseif m == "app" then
        if code == S.cfg.pin then
            local t, ld = S.pendingApp, S.pendingLaunch
            S.pinMode, S.pendingApp, S.pendingLaunch = nil, nil, nil
            if t then enterAppDirect(t, ld) end
        else S.pinMsg, S.pinMsgCol = tr("pin_wrong"), colors.red end
    elseif m == "set1" then
        S.tempNewPin, S.pinMode = code, "set2"
        S.pinMsg, S.pinMsgCol = tr("pin_set2"), colors.yellow
    elseif m == "set2" then
        if code == S.tempNewPin then
            S.cfg.pin = S.tempNewPin
            saveCfg()
            S.tempNewPin, S.pinMode = nil, nil
            if not S.cfg.localPrompted then startLocalProbe(false) else syncMode() end
        else
            S.tempNewPin, S.pinMode = nil, "set1"
            S.pinMsg, S.pinMsgCol = tr("pin_mis"), colors.red
        end
    elseif m == "chg_old" then
        if code == S.cfg.pin then
            S.pinMode, S.pinMsg, S.pinMsgCol = "chg_new", tr("pin_new"), colors.cyan
        else S.pinMsg, S.pinMsgCol = tr("pin_wrong"), colors.red end
    elseif m == "own_pin" then
        if code == S.cfg.pin then
            S.pinMsg, S.pinMsgCol = tr("otp_sending"), colors.yellow
            NET.send({ type = "req_otp", purpose = "owner" })
        else S.pinMsg, S.pinMsgCol = tr("pin_wrong"), colors.red end
    elseif isOtp(m) then
        local purp = otpPurpose(m)
        S.pinMsg, S.pinMsgCol = tr("otp_verifying"), colors.yellow
        S.otpPending = { purpose = purp, code = code, sentAt = now(), retries = 0 }
        NET.send({ type = "verify_otp", purpose = purp, code = code })
    elseif m == "chg_new" then
        S.tempNewPin, S.pinMode = code, "chg_cfm"
        S.pinMsg, S.pinMsgCol = tr("pin_cfm"), colors.yellow
    elseif m == "chg_cfm" then
        if code == S.tempNewPin then
            S.cfg.pin = S.tempNewPin
            saveCfg()
            S.tempNewPin, S.pinMode = nil, nil
            enterAppDirect("setting")
            local stApp = AM.get("setting")
            if stApp and stApp.setFeedback then stApp.setFeedback(true, tr("pin_upd")) end
        else
            S.tempNewPin, S.pinMode = nil, "chg_new"
            S.pinMsg, S.pinMsgCol = tr("pin_mis"), colors.red
        end
    end
end

local function submitOwner()
    local nm = S.ownerInput:match("^%s*(.-)%s*$")
    if not nm or #nm < 1 or #nm > 16 or not nm:match("^[%w_]+$") then
        S.ownerMsg, S.ownerMsgCol = tr("own_bad"), colors.red
        return
    end
    S.ownerMsg, S.ownerMsgCol = tr("own_sending"), colors.yellow
    if S.ownerMode == "setup" then NET.send({ type = "register", owner = nm })
    elseif S.ownerMode == "change" then NET.send({ type = "commit_owner", newOwner = nm }) end
end

local function cancelPin()
    if S.pinMode == "app" then S.pinMode, S.pendingApp, S.pendingLaunch, S.pinInput = nil, nil, nil, ""
    elseif S.pinMode == "otp_reg" then S.pinMode, S.pinInput, S.ownerMode = nil, "", "setup"
    elseif S.pinMode == "otp_new_own" then S.pinMode, S.pinInput, S.ownerMode = nil, "", "change"
    elseif S.pinMode ~= "boot" and S.pinMode ~= "set1" and S.pinMode ~= "set2" then
        S.pinMode, S.tempNewPin, S.pinInput = nil, nil, ""
        enterAppDirect("setting")
        local stApp = AM.get("setting")
        if stApp and stApp.setFeedback then stApp.setFeedback(false, tr("pin_cancel")) end
    end
end

local function applyAuth(p)
    S.auth.status = p.status or "unregistered"
    S.auth.owner = p.owner
    S.auth.isMaster = (p.isMaster == true)
    S.auth.nodeId = p.nodeId or S.auth.nodeId
    S.auth.serverName = p.serverName or S.auth.serverName
    S.auth.adminMcId = p.adminMcId or S.auth.adminMcId
    S.auth.apps = p.apps or { player = false, world = false, rules = false, datapack = false, setting = true }
    if p.onlinePlayers then S.playerChoices = p.onlinePlayers end

    if S.auth.status == "active" then
        S.cfg.localPrompted = true
        S.cfg.localNodeId = S.auth.nodeId
        S.cfg.localServerName = S.auth.serverName
        S.cfg.localAdminMcId = S.auth.adminMcId
        S.cfg.owner = S.auth.owner
        saveCfg()
        if S.probe.state == "pending" or S.probe.state == "rejected" or S.probe.state == "found" then
            S.probe.state = nil
        end
        if S.ownerMode == "setup" then S.ownerMode = nil end
        if S.activeAppId then
            local app = AM.get(S.activeAppId)
            if not AM.canAccess(ctx, app) then
                closeCurrentApp()
                S.deskMsg, S.deskMsgUntil = tr("desk_dis"), now() + 3
            end
        end
        syncMode()
    elseif S.auth.status == "rejected" then
        if S.activeAppId then
            local app = AM.get(S.activeAppId)
            if app and app.localOnly then closeCurrentApp() end
        end
        if S.probe.state == "pending" then S.probe.state = "rejected" end
    end
end

local function handlePacket(sid, p)
    local t = p.type
    if t == "probe_ack" then
        if S.probe.state == "scanning" then
            NET.markRx(sid)
            S.probe.node = {
                serverCid = sid,
                nodeId = p.nodeId,
                serverName = p.serverName,
                adminMcId = p.adminMcId
            }
            S.probe.state = "found"
        end
        return
    end

    if t == "hb_ack" then
        local rtt = tonumber(p.t) and (os.epoch("utc") - tonumber(p.t)) or nil
        NET.markRx(sid, rtt)
        return
    end
    NET.markRx(sid)
    if t == "node_revoked" then
        S.auth.status = "rejected"
        if S.activeAppId then
            local app = AM.get(S.activeAppId)
            if app and app.localOnly then closeCurrentApp() end
        end
        S.deskMsg, S.deskMsgUntil = tr("loc_revoked"), now() + 4.0
        return
    elseif t == "auth_state" then applyAuth(p) return
    elseif t == "player_choices" then S.playerChoices = p.players or {} return
    elseif t == "desktop" then
        S.desktopInfo.playerCount = p.playerCount or 0
        S.desktopInfo.daytime = p.daytime or 0
        S.desktopInfo.pendingCount = p.pendingCount or 0
        return
    elseif t == "tablet_reg_res" then
        if p.ok then
            S.probe.state = nil
            SFX.play("ok")
            S.deskMsg, S.deskMsgUntil = tostring(p.msg or "Local Node Bound!"), now() + 3.5
        else
            S.probe.state = nil
            SFX.play("error")
            S.deskMsg, S.deskMsgUntil = tostring(p.msg or "Bind failed"), now() + 4.5
        end
        return
    elseif t == "reg_res" then
        if p.ok and p.needOtp then
            S.ownerMode = nil
            S.pinMode, S.pinInput = "otp_reg", ""
            S.otpTarget = p.owner or ""
            S.otpExpires = now() + (p.ttl or 60)
            S.pinMsg, S.pinMsgCol = p.msg or "", colors.lime
        else
            S.ownerMsg, S.ownerMsgCol = p.msg or "", colors.red
        end
        return
    elseif t == "otp_sent" then
        if p.ok then
            local mMap = { reg_owner = "otp_reg", owner = "otp_owner", new_owner_otp = "otp_new_own" }
            S.pinMode = mMap[p.purpose] or S.pinMode
            S.pinInput = ""
            S.otpTarget = p.owner or S.otpTarget
            S.otpExpires = now() + (p.ttl or 60)
            S.pinMsg, S.pinMsgCol = p.msg or "", colors.lime
        else
            S.pinMsg, S.pinMsgCol = p.msg or "", colors.red
        end
        return
    elseif t == "otp_res" then
        S.otpPending = nil
        if p.ok then
            SFX.play("ok")
            S.pinInput = ""
            if p.purpose == "owner" then
                S.pinMode, S.ownerMode, S.ownerInput = nil, "change", ""
                S.ownerMsg, S.ownerMsgCol = tr("own_hint"), colors.cyan
                NET.send({ type = "req_players" })
            elseif p.purpose == "reg_owner" then
                S.pinMode = nil
                if p.pending then
                    S.cfg.localPrompted = true
                    saveCfg()
                    S.probe.state = "pending"
                elseif p.isMaster then
                    S.probe.state = nil
                end
            elseif p.purpose == "new_owner_otp" then
                S.pinMode = nil
                if p.isMaster then
                    enterAppDirect("setting")
                    local stApp = AM.get("setting")
                    if stApp and stApp.setFeedback then stApp.setFeedback(true, p.msg or "") end
                elseif p.pending then
                    S.probe.state = "pending"
                end
            end
        else
            SFX.play("error")
            S.pinInput = ""
            S.pinMsg, S.pinMsgCol = p.msg or "", colors.red
        end
        return
    elseif t == "owner_res" then
        if p.ok and p.needNewOtp then
            S.ownerMode = nil
            S.pinMode, S.pinInput = "otp_new_own", ""
            S.otpTarget = p.owner or ""
            S.otpExpires = now() + (p.ttl or 60)
            S.pinMsg, S.pinMsgCol = p.msg or "", colors.lime
        else
            S.ownerMsg, S.ownerMsgCol = p.msg or "", colors.red
        end
        return
    end

    for _, app in ipairs(AM.list) do
        if type(app.onPacket) == "function" then
            local ok, err = pcall(app.onPacket, ctx, p)
            if not ok and app.id == S.activeAppId then
                S.appCrash = { id = app.id, err = tostring(err) }
            end
        end
    end
end

local function nextCloudField()
    local order
    if S.cld.tab == "login" then order = { "acc", "pass" }
    elseif S.cld.tab == "reg" then order = { "user", "email", "code", "pass", "pass2" }
    else order = { "email", "code", "pass", "pass2" } end
    for i, f in ipairs(order) do
        if S.cld.focus == f then
            S.cld.focus = order[(i % #order) + 1]
            return
        end
    end
    S.cld.focus = order[1]
end

local function playReleaseSfx(kind)
    if type(kind) ~= "string" then SFX.play("tap") return end
    if kind == "sys_pin_d" or kind == "sys_lock_now" or kind == "set_cycle_theme" or kind == "set_cycle_sfx" or kind == "set_lock" then
        return
    elseif kind == "sys_open_app" or kind == "sys_open_node_card" then
        SFX.play("open")
    elseif kind == "sys_go_home" or kind:find("back") or kind:find("cancel") then
        SFX.play("back")
    elseif kind:find("prev") or kind:find("next") or kind:find("_tab") or kind:find("_cat") or kind:find("_mkt") or kind:find("_flt") then
        SFX.play("page")
    else
        SFX.play("tap")
    end
end

local function injectCharToCurrent(ch)
    if type(ch) ~= "string" or #ch == 0 then return false end
    if not S.setupLang and DEV.type == "tablet" and (not S.cfg.cloudActivated or not S.cfg.tabletBound) then
        if ch:match("^%d$") and #S.t2fa.input < 6 then
            S.t2fa.input = S.t2fa.input .. ch
            SFX.play("pin", tonumber(ch) or 0)
            return true
        end
    elseif not S.setupLang and not S.cfg.cloudActivated then
        local f = S.cld.focus
        local maxL = (f == "code") and 6 or 64
        if (f == "code" and ch:match("^%d$")) or (f ~= "code" and ch:match("^[%g]$")) then
            if #S.cld[f] < maxL then S.cld[f] = S.cld[f] .. ch return true end
        end
    elseif S.ownerMode ~= nil then
        if ch:match("^[%w_]$") and #S.ownerInput < 16 then S.ownerInput = S.ownerInput .. ch return true end
    elseif S.pinMode ~= nil then
        if ch:match("^%d$") then submitDigit(ch) return true end
    elseif S.activeAppId and not S.appCrash then
        local app = AM.get(S.activeAppId)
        if app and type(app.onChar) == "function" then
            local ok, chg = pcall(app.onChar, ctx, ch)
            if not ok then S.appCrash = { id = S.activeAppId, err = tostring(chg) } return true end
            return chg == true
        end
    end
    return false
end

local function injectTextToCurrent(txt)
    if type(txt) ~= "string" or #txt == 0 then return false end
    if S.activeAppId and not S.appCrash then
        local app = AM.get(S.activeAppId)
        if app and type(app.onPaste) == "function" then
            local ok, chg = pcall(app.onPaste, ctx, txt)
            if not ok then S.appCrash = { id = S.activeAppId, err = tostring(chg) } return true end
            return chg == true
        end
    end
    local any = false
    for _, ch in ipairs(UI.uchars(txt)) do
        if injectCharToCurrent(ch) then any = true end
    end
    return any
end

local function injectKeyToCurrent(key)
    if not key then return false end
    if not S.setupLang and DEV.type == "tablet" and (not S.cfg.cloudActivated or not S.cfg.tabletBound) then
        if key == keys.backspace and #S.t2fa.input > 0 then S.t2fa.input = S.t2fa.input:sub(1, -2) return true
        elseif key == keys.enter and #S.t2fa.input == 6 then submitTablet2FA() return true end
    elseif not S.setupLang and not S.cfg.cloudActivated then
        local f = S.cld.focus
        if key == keys.backspace and #S.cld[f] > 0 then S.cld[f] = S.cld[f]:sub(1, -2) return true
        elseif key == keys.tab then nextCloudField() return true
        elseif key == keys.enter then
            local isLast = (S.cld.tab == "login" and f == "pass") or (S.cld.tab ~= "login" and f == "pass2")
            if isLast then doCloudSubmit() else nextCloudField() end
            return true
        end
    elseif S.ownerMode ~= nil then
        if key == keys.backspace and #S.ownerInput > 0 then S.ownerInput = S.ownerInput:sub(1, -2) return true
        elseif key == keys.enter then submitOwner() return true end
    elseif S.pinMode ~= nil then
        if key == keys.backspace and #S.pinInput > 0 then S.pinInput = S.pinInput:sub(1, -2) return true
        elseif key == keys.escape then cancelPin() return true end
    elseif S.activeAppId and not S.appCrash then
        local app = AM.get(S.activeAppId)
        if app and type(app.onKey) == "function" then
            local ok, chg = pcall(app.onKey, ctx, key)
            if not ok then S.appCrash = { id = S.activeAppId, err = tostring(chg) } return true end
            return chg == true
        end
    end
    return false
end

local function executeHit(hb)
    if not hb then return false end
    local vHandled, vEv, vVal = VKB.handleHit(hb)
    if vHandled then
        SFX.play("tap")
        if vEv == "char" then injectCharToCurrent(vVal)
        elseif vEv == "paste" then injectTextToCurrent(vVal)
        elseif vEv == "key" then injectKeyToCurrent(vVal) end
        return true
    end
    local k, v = hb.kind, hb.val
    playReleaseSfx(k)

    if k == "sys_lock_now" then lockNow() return true
    elseif k == "sys_go_home" then goHome() return true
    elseif k == "sys_crash_reload" then AM.reloadAll() goHome() return true
    elseif k == "sys_open_app" then openApp(v) return true
    elseif k == "sys_open_node_card" then openApp("setting", { openView = "node" }) return true
    elseif k == "sys_desk_prev" then S.deskPage = math.max(1, S.deskPage - 1) return true
    elseif k == "sys_desk_next" then S.deskPage = S.deskPage + 1 return true
    elseif k == "sys_sort_enter" then S.deskEdit, S.deskEditSel = true, nil return true
    elseif k == "sys_sort_done" then S.deskEdit, S.deskEditSel = false, nil return true
    elseif k == "sys_sort_reset" then
        AM.resetOrder(ctx)
        S.deskEditSel, S.deskPage = nil, 1
        S.deskMsg, S.deskMsgUntil = tr("sort_reset_ok"), now() + 2.5
        return true
    elseif k == "sys_sort_pick" then
        if not S.deskEditSel then
            S.deskEditSel = v
        elseif S.deskEditSel == v then
            S.deskEditSel = nil
        else
            if AM.swapOrder(ctx, S.deskEditSel, v) then
                S.deskMsg, S.deskMsgUntil = tr("sort_swapped"), now() + 2.0
            end
            S.deskEditSel = nil
        end
        return true
    elseif k == "sys_sort_mv" and S.deskEditSel then
        local newIdx = AM.moveOrder(ctx, S.deskEditSel, v)
        if newIdx then S.deskPage = math.ceil(newIdx / 6) end
        return true
    elseif k == "sys_sort_top" and S.deskEditSel then
        local newIdx = AM.moveOrderTop(ctx, S.deskEditSel)
        if newIdx then S.deskPage = 1 end
        return true
    elseif k == "sys_pick_lang" then
        S.cfg.lang, S.cfg.langSet, S.setupLang = v, true, false
        saveCfg()
        if DEV.type == "tablet" and (not S.cfg.cloudActivated or not S.cfg.tabletBound) then
            startTablet2FA()
        elseif S.cfg.cloudActivated and S.cfg.pin then
            S.pinMode, S.pinMsg, S.pinMsgCol = "boot", tr("pin_enter"), colors.lime
        end
        return true
    elseif k == "sys_cld_to_lang" then
        if S.cld.tab == "reset" then
            S.cld.tab, S.cld.focus, S.cld.msg = "login", "acc", ""
            S.cld.pass, S.cld.pass2, S.cld.code = "", "", ""
        else
            S.setupLang = true
        end
        return true
    elseif k == "cld_tab" then
        S.cld.tab = v
        S.cld.focus = (v == "login") and "acc" or "user"
        S.cld.pass, S.cld.pass2, S.cld.msg = "", "", ""
        return true
    elseif k == "cld_forgot" then
        S.cld.tab = "reset"
        if S.cld.acc:find("@") and S.cld.email == "" then S.cld.email = S.cld.acc end
        S.cld.focus = (S.cld.email == "") and "email" or "code"
        S.cld.pass, S.cld.pass2, S.cld.code, S.cld.msg = "", "", "", ""
        return true
    elseif k == "cld_focus" then S.cld.focus = v return true
    elseif k == "cld_clr_field" then S.cld[S.cld.focus] = "" return true
    elseif k == "cld_send_code" then doCloudSendCode() return true
    elseif k == "cld_submit" then doCloudSubmit() return true
    elseif k == "probe_skip" then
        S.probe.state = nil
        S.cfg.localPrompted = true
        saveCfg()
        return true
    elseif k == "probe_bind" then
        if S.probe.node then
            NET.serverId = S.probe.node.serverCid
            if DEV.type == "tablet" then
                S.probe.state = "pending"
                NET.send({
                    type = "register_tablet",
                    pairedPocketCid = S.cfg.pairedPocketCid,
                    owner = S.cfg.pairedOwner,
                    cloudUser = S.cfg.cloudUser,
                    cloudEmail = S.cfg.cloudEmail
                })
            else
                S.probe.state = nil
                S.ownerMode = "setup"
                S.ownerInput = S.cfg.cloudUser or ""
                S.ownerMsg, S.ownerMsgCol = tr("own_hint"), colors.lightGray
                NET.send({ type = "hello", needPlayers = true, cloudUser = S.cfg.cloudUser, cloudEmail = S.cfg.cloudEmail })
                NET.send({ type = "req_players" })
            end
        end
        return true
    elseif k == "sys_own_clr" then S.ownerInput = "" return true
    elseif k == "sys_own_pick" then S.ownerInput = v return true
    elseif k == "sys_own_submit" then submitOwner() return true
    elseif k == "sys_own_back" then
        local wasSetup = (S.ownerMode == "setup")
        S.ownerMode = nil
        if wasSetup then
            S.cfg.localPrompted = true
            saveCfg()
        else
            enterAppDirect("setting")
        end
        return true
    elseif k == "sys_re_setup" then
        S.probe.state = nil
        S.ownerMode, S.ownerInput = "setup", S.auth.owner or S.cfg.cloudUser or ""
        S.ownerMsg, S.ownerMsgCol = tr("own_hint"), colors.lightGray
        NET.send({ type = "req_players" })
        return true
    elseif k == "t2fa_d" then if #S.t2fa.input < 6 then S.t2fa.input = S.t2fa.input .. v SFX.play("pin", tonumber(v) or 0) end return true
    elseif k == "t2fa_clr" then S.t2fa.input = "" return true
    elseif k == "t2fa_del" then if #S.t2fa.input > 0 then S.t2fa.input = S.t2fa.input:sub(1, -2) end return true
    elseif k == "t2fa_regen" then startTablet2FA() return true
    elseif k == "t2fa_submit" then submitTablet2FA() return true
    elseif k == "t2fa_lang" then S.setupLang = true return true
    elseif k == "t2fa_logout" then logoutCloud() return true
    elseif k == "sys_cycle_scale" then if ctx.cycleScale then ctx.cycleScale() end return true
    elseif k == "tab_skip_pin" and DEV.type == "tablet" then
        S.pinMode, S.pinInput, S.tempNewPin = nil, "", nil
        if not S.cfg.localPrompted then startLocalProbe(false) else syncMode() end
        return true
    elseif k == "sys_pin_d" then submitDigit(v) return true
    elseif k == "sys_pin_clr" then S.pinInput = "" return true
    elseif k == "sys_pin_del" then if #S.pinInput > 0 then S.pinInput = S.pinInput:sub(1, -2) end return true
    elseif k == "sys_pin_back" then cancelPin() return true
    elseif k == "sys_otp_resend" then
        local purp = otpPurpose(S.pinMode)
        if purp then
            S.pinInput = ""
            S.pinMsg, S.pinMsgCol = tr("otp_sending"), colors.yellow
            NET.send({ type = "resend_otp", purpose = purp, owner = S.otpTarget })
        end
        return true
    end

    if S.activeAppId and not S.appCrash then
        local app = AM.get(S.activeAppId)
        if app and type(app.onClick) == "function" then
            local ok, changed = pcall(app.onClick, ctx, hb)
            if not ok then S.appCrash = { id = S.activeAppId, err = tostring(changed) } return true end
            return changed == true
        end
    end
    return false
end

local function initContext()
    NET.langProvider = function() return S.cfg.lang end
    ctx.cfg = S.cfg
    ctx.auth = S.auth
    ctx.desktopInfo = S.desktopInfo
    ctx.device = DEV
    ctx.ui = UI
    ctx.sfx = SFX
    ctx.vkb = VKB
    ctx.openVkb = function() if DEV.type == "tablet" then VKB.show() end end
    ctx.closeVkb = function() VKB.hide() end
    ctx.toggleVkb = function() if DEV.type == "tablet" then VKB.toggle() end end
    ctx.setAppScale = function(sc) UI.setAppScale(sc) end
    ctx.startWallWizard = startWallWizard
    ctx.clearWallConfig = clearWallConfig
    ctx.enterWallMode = function(sc) return UI.enterWallMode(sc) end
    ctx.exitWallMode = function() UI.exitWallMode() end
    ctx.getWallConfig = function() return S.cfg.wall end
    -- v11.4.2 影院与 4x3 集群扩展接口
    ctx.suspendDisplay = function() UI.suspendDisplay() end
    ctx.resumeDisplay = function() UI.resumeDisplay() end
    ctx.isDisplaySuspended = function() return UI.suspended == true end
    ctx.setCinemaActive = function(act) UI.setCinemaActive(act) end
    ctx.setPrimaryMonitorSide = function(side)
        S.cfg.primaryMonSide = (type(side) == "string" and side ~= "") and side or nil
        saveCfg()
        UI.setPrimaryMonitorPref(S.cfg.primaryMonSide)
        if not UI.suspended and not UI.wallActive then
            UI.setupDisplay(S.cfg.displayPref, S.cfg.scalePref, false)
        end
    end
    ctx.injectText = injectTextToCurrent
    ctx.injectKey = injectKeyToCurrent
    ctx.getActiveApp = function() return S.activeAppId or "desktop" end
    ctx.toggleDisplay = function()
        if DEV.type ~= "tablet" then return end
        S.cfg.displayPref = (S.cfg.displayPref == "builtin") and "auto" or "builtin"
        saveCfg()
        UI.setupDisplay(S.cfg.displayPref, S.cfg.scalePref)
    end
    ctx.cycleScale = function()
        if DEV.type ~= "tablet" then return end
        S.cfg.scalePref = UI.nextScale(S.cfg.scalePref or "auto")
        saveCfg()
        UI.setupDisplay(S.cfg.displayPref, S.cfg.scalePref)
    end
    ctx.playSfx = function(kind, arg) SFX.play(kind, arg) end
    local okDfpwm, dfpwmLib = pcall(require, "cc.audio.dfpwm")
    ctx.dfpwm = (okDfpwm and type(dfpwmLib) == "table") and dfpwmLib or nil
    ctx.net = NET
    ctx.nbt = NBT
    ctx.apps = AM
    ctx.updater = UPD
    ctx.lang = LANG
    ctx.CORE_APPS = CORE_APPS
    ctx.now = now
    ctx.clock = clockStr
    ctx.tr = tr
    ctx.effName = function(ef) return LANG.effName(S.cfg.lang, ef) end
    ctx.saveCfg = saveCfg
    ctx.goHome = goHome
    ctx.openApp = openApp
    ctx.lockNow = lockNow
    ctx.syncMode = syncMode
    ctx.redraw = render
    ctx.toast = function(msg) S.deskMsg, S.deskMsgUntil = msg, now() + 3.5 SFX.play("toast") end
    ctx.setClipboard = function(txt) S.clipboard = tostring(txt or "") end
    ctx.getClipboard = function() return S.clipboard or "" end
    ctx.startLocalProbe = startLocalProbe
    ctx.unbindLocal = unbindLocal
    ctx.logoutCloud = logoutCloud
    ctx.startChangePin = function()
        closeCurrentApp()
        S.pinMode, S.pinInput, S.tempNewPin = "chg_old", "", nil
        S.pinMsg, S.pinMsgCol = tr("pin_old"), colors.yellow
    end
    ctx.startChangeOwner = function()
        if S.auth.status ~= "active" then return end
        closeCurrentApp()
        S.pinMode, S.pinInput = "own_pin", ""
        S.pinMsg, S.pinMsgCol = tr("pin_enter"), colors.yellow
    end
end

local function renderBootSplash()
    local b, w, h = UI.beginFrame()
    local cy = math.max(5, math.floor(h / 2) - 2)
    local bw = math.min(24, w - 2)
    local bx = math.floor((w - bw) / 2) + 1
    UI.card(bx, cy, bw, 4, colors.cyan, colors.gray)
    b.setBackgroundColor(colors.gray)
    b.setCursorPos(bx + 2, cy + 1) b.setTextColor(colors.white) b.write(UI.center("STEALTH OS", bw - 3))
    b.setCursorPos(bx + 2, cy + 2) b.setTextColor(colors.cyan)  b.write(UI.center("v11.4.2 Cinema", bw - 3))
    b.setBackgroundColor(colors.black)
    UI.bar(bx, cy + 5, bw, 0.75, colors.cyan)
    b.setCursorPos(1, h - 1) b.setTextColor(colors.lightGray) b.write(UI.center("Present By Bingkler", w))
    UI.endFrame()
end

local APP_FWD_EVENTS = {
    websocket_success = true,
    websocket_failure = true,
    websocket_message = true,
    websocket_closed  = true,
    speaker_audio_empty = true,
    cinema_audio_wake = true
}

function K.boot()
    loadCfg()
    UI.setPrimaryMonitorPref(S.cfg.primaryMonSide)
    UI.setWallConfig(S.cfg.wall)
    UI.init(S.cfg.displayPref, S.cfg.scalePref)
    UI.applyTheme(S.cfg.theme)
    SFX.setMode(S.cfg.sfxMode or "normal")
    SFX.refresh()
    renderBootSplash()
    SFX.play("boot")

    NET.ensureModem(true)
    initContext()
    AM.reloadAll()
    sleep(0.32)

    if not S.setupLang then
        if DEV.type == "tablet" and (not S.cfg.cloudActivated or not S.cfg.tabletBound) then
            startTablet2FA()
        elseif S.cfg.cloudActivated then
            if S.cfg.pin then
                S.pinMode, S.pinMsg, S.pinMsgCol = "boot", tr("pin_enter"), colors.lightGray
            elseif not S.cfg.localPrompted then
                startLocalProbe(false)
            end
            if S.cfg.localNodeId and NET.hasModem then
                NET.send({ type = "hello", needPlayers = false, cloudUser = S.cfg.cloudUser, cloudEmail = S.cfg.cloudEmail, t = os.epoch("utc") })
            end
        end
    end
    render()

    local uiTimer = os.startTimer(0.5)
    local hbTimer = os.startTimer(2.5)
    local lastUiTick = now()
    local lastHbTick = now()
    local touchRelTimer = nil
    local touchRelHb = nil

    while true do
        local ev, p1, p2, p3, p4 = os.pullEvent()
        -- 自愈看门狗：就算某个第三方应用同步调用了 sleep() 吃掉定时器事件，系统时钟与后台协同引擎也能瞬间自愈！
        local _tn = now()
        if (_tn - lastUiTick) > 2.2 then
            lastUiTick = _tn
            uiTimer = os.startTimer(0.2)
        end
        if (_tn - lastHbTick) > 6.5 then
            lastHbTick = _tn
            hbTimer = os.startTimer(0.5)
        end
        if APP_FWD_EVENTS[ev] then
            if S.activeAppId and not S.appCrash then
                local app = AM.get(S.activeAppId)
                if app and type(app.onEvent) == "function" then
                    local ok, chg = pcall(app.onEvent, ctx, ev, p1, p2, p3, p4)
                    if not ok then S.appCrash = { id = S.activeAppId, err = tostring(chg) } render()
                    elseif chg then render() end
                end
            end
        elseif ev == "peripheral" or ev == "peripheral_detach" then
            NET.invalidateModem()
            NET.ensureModem(true)
            SFX.invalidate()
            SFX.refresh()
            if DEV.type == "tablet" and not UI.wallActive and not UI.suspended and not UI.cinemaActive and not S.wallWiz then
                UI.standbySecondaryMonitors()
            end
        elseif ev == "http_success" or ev == "http_failure" then
            if UPD.handleHttpEvent(ctx, ev, p1, p2) then
                render()
            elseif type(p1) == "string" and p1:find("/flashchat/invites", 1, true) then
                if ev == "http_success" and p2 then
                    local raw = p2.readAll() or ""
                    p2.close()
                    local jok, d = pcall(textutils.unserializeJSON, raw)
                    if jok and type(d) == "table" and d.ok and type(d.invites) == "table" and #d.invites > 0 then
                        local inv = d.invites[1]
                        local fromU = tostring(inv.from_username or "?")
                        S.deskMsg, S.deskMsgUntil = tr("fc_inv_toast", fromU), now() + 5.0
                        local spk = peripheral.find("speaker")
                        if spk and type(spk.playNote) == "function" then pcall(spk.playNote, "bell", 0.8, 18) end
                        if S.auth.status == "active" then
                            NET.send({ type = "fc_notify_self", from = fromU, isInvite = true })
                        end
                        render()
                    end
                end
            else
                for _, app in ipairs(AM.list) do
                    if type(app.onBgHttp) == "function" then
                        local ok, handled = pcall(app.onBgHttp, ctx, ev, p1, p2, p3)
                        if ok and handled then render() break end
                    end
                end
            end
        elseif ev == "rednet_message" and type(p2) == "table" then
            if p3 == NET.PROTOCOL then
                handlePacket(p1, p2)
                render()
            elseif type(p3) == "string" then
                local needR = false
                if S.activeAppId and not S.appCrash then
                    local app = AM.get(S.activeAppId)
                    if app and type(app.onProtoPacket) == "function" then
                        local ok, chg = pcall(app.onProtoPacket, ctx, p3, p1, p2)
                        if not ok then S.appCrash = { id = S.activeAppId, err = tostring(chg) } needR = true
                        elseif chg then needR = true end
                    end
                end
                for _, bgApp in ipairs(AM.list) do
                    if type(bgApp.onBgProtoPacket) == "function" then
                        local ok, chg = pcall(bgApp.onBgProtoPacket, ctx, p3, p1, p2)
                        if ok and chg then needR = true end
                    end
                end
                if needR then render() end
            end
        elseif ev == "modem_message" then
            local sid, pkt, proto = NET.unwrapProtoMessage(p1, p2, p3, p4)
            if sid and pkt then
                if proto == NET.PROTOCOL then
                    handlePacket(sid, pkt)
                    render()
                else
                    local needR = false
                    if S.activeAppId and not S.appCrash then
                        local app = AM.get(S.activeAppId)
                        if app and type(app.onProtoPacket) == "function" then
                            local ok, chg = pcall(app.onProtoPacket, ctx, proto, sid, pkt)
                            if not ok then S.appCrash = { id = S.activeAppId, err = tostring(chg) } needR = true
                            elseif chg then needR = true end
                        end
                    end
                    for _, bgApp in ipairs(AM.list) do
                        if type(bgApp.onBgProtoPacket) == "function" then
                            local ok, chg = pcall(bgApp.onBgProtoPacket, ctx, proto, sid, pkt)
                            if ok and chg then needR = true end
                        end
                    end
                    if needR then render() end
                end
            end
        elseif ev == "mouse_click" then
            if p1 == 1 then
                local hb = UI.hitTest(p2, p3)
                if hb then
                    UI.setPressed(hb, true)
                    SFX.play("press_down")
                    render()
                elseif UI.pressed then
                    UI.clearPressed()
                    render()
                end
            end
        elseif ev == "mouse_drag" then
            if p1 == 1 and UI.pressed then
                local inside = UI.pointInHit(UI.pressed.hb, p2, p3)
                if inside ~= UI.pressed.active then
                    UI.pressed.active = inside
                    render()
                end
            end
        elseif ev == "monitor_touch" then
            if S.wallWiz then
                handleWallWizardTouch(p1)
            elseif UI.wallActive and S.activeAppId and not S.appCrash then
                local app = AM.get(S.activeAppId)
                if app and type(app.onWallTouch) == "function" then
                    local ok, chg = pcall(app.onWallTouch, ctx, p1, p2, p3)
                    if not ok then
                        if UI.wallActive then UI.exitWallMode() end
                        S.appCrash = { id = S.activeAppId, err = tostring(chg) }
                        render()
                    elseif chg then
                        render()
                    end
                end
            elseif UI.suspended and S.activeAppId and not S.appCrash then
                -- 共享主屏让权期间：将外接屏触摸交给前台应用自行处理（如双击退回桌面 / 4x3 PPT 翻页）
                local app = AM.get(S.activeAppId)
                if app and type(app.onMonitorTouch) == "function" then
                    local ok, chg = pcall(app.onMonitorTouch, ctx, p1, p2, p3)
                    if not ok then
                        UI.setCinemaActive(false)
                        UI.resumeDisplay()
                        S.appCrash = { id = S.activeAppId, err = tostring(chg) }
                        render()
                    elseif chg then
                        render()
                    end
                end
            elseif UI.monSide and p1 == UI.monSide and (not UI.suspended) then
                local hb = UI.hitTest(p2, p3)
                if hb then
                    if touchRelTimer then pcall(os.cancelTimer, touchRelTimer) end
                    UI.setPressed(hb, true)
                    SFX.play("press_down")
                    render()
                    touchRelHb = hb
                    touchRelTimer = os.startTimer(0.06)
                end
            elseif UI.cinemaActive and S.activeAppId and not S.appCrash then
                local app = AM.get(S.activeAppId)
                if app and type(app.onMonitorTouch) == "function" then
                    local ok, chg = pcall(app.onMonitorTouch, ctx, p1, p2, p3)
                    if ok and chg then render() end
                end
            end
        elseif ev == "monitor_resize" and UI.monSide and p1 == UI.monSide and (not UI.suspended) then
            if not UI.shouldIgnoreResize() then
                UI.setupDisplay(S.cfg.displayPref, S.cfg.scalePref, true)
                render()
            end
        elseif ev == "mouse_up" then
            if p1 == 1 and UI.pressed then
                local pr = UI.pressed
                UI.clearPressed()
                local inside = UI.pointInHit(pr.hb, p2, p3)
                if inside or pr.active then
                    executeHit(pr.hb)
                else
                    SFX.play("cancel")
                end
                render()
            end
        elseif ev == "char" then
            if not S.setupLang and DEV.type == "tablet" and (not S.cfg.cloudActivated or not S.cfg.tabletBound) then
                if p1:match("^%d$") and #S.t2fa.input < 6 then S.t2fa.input = S.t2fa.input .. p1 SFX.play("pin", tonumber(p1) or 0) render() end
            elseif not S.setupLang and not S.cfg.cloudActivated then
                local f = S.cld.focus
                local maxL = (f == "code") and 6 or 64
                if (f == "code" and p1:match("^%d$")) or (f ~= "code" and p1:match("^[%g]$")) then
                    if #S.cld[f] < maxL then S.cld[f] = S.cld[f] .. p1 render() end
                end
            elseif DEV.type == "tablet" and not S.cfg.tabletBound then
                if p1:match("^%d$") and #S.t2fa.input < 6 then S.t2fa.input = S.t2fa.input .. p1 SFX.play("pin", tonumber(p1) or 0) render() end
            elseif S.ownerMode ~= nil then
                if p1:match("^[%w_]$") and #S.ownerInput < 16 then S.ownerInput = S.ownerInput .. p1 render() end
            elseif S.pinMode ~= nil then
                if p1:match("^%d$") then submitDigit(p1) render() end
            elseif S.activeAppId and not S.appCrash then
                local app = AM.get(S.activeAppId)
                if app and type(app.onChar) == "function" then
                    local ok, chg = pcall(app.onChar, ctx, p1)
                    if not ok then S.appCrash = { id = S.activeAppId, err = tostring(chg) } render()
                    elseif chg then render() end
                end
            end
        elseif ev == "paste" and type(p1) == "string" and #p1 > 0 then
            if not S.setupLang and not S.cfg.cloudActivated then
                local f = S.cld.focus
                local maxL = (f == "code") and 6 or 64
                local chg = false
                for _, ch in ipairs(UI.uchars(p1)) do
                    if (f == "code" and ch:match("^%d$")) or (f ~= "code" and ch:match("^[%g]$")) then
                        if #S.cld[f] < maxL then S.cld[f] = S.cld[f] .. ch chg = true end
                    end
                end
                if chg then render() end
            elseif S.activeAppId and not S.appCrash then
                local app = AM.get(S.activeAppId)
                if app and type(app.onPaste) == "function" then
                    local ok, chg = pcall(app.onPaste, ctx, p1)
                    if not ok then S.appCrash = { id = S.activeAppId, err = tostring(chg) } render()
                    elseif chg then render() end
                elseif app and type(app.onChar) == "function" then
                    local anyChg = false
                    for _, ch in ipairs(UI.uchars(p1)) do
                        local ok, chg = pcall(app.onChar, ctx, ch)
                        if not ok then S.appCrash = { id = S.activeAppId, err = tostring(chg) } render() anyChg = false break
                        elseif chg then anyChg = true end
                    end
                    if anyChg then render() end
                end
            end
        elseif ev == "key" then
            if UI.pressed then UI.clearPressed() end
            if S.wallWiz then if p1 == keys.escape then cancelWallWizard() render() end
            elseif DEV.type == "tablet" and p1 == keys.f2 and not UI.suspended then ctx.toggleDisplay() render()
            elseif DEV.type == "tablet" and p1 == keys.f3 and not UI.suspended then ctx.cycleScale() render()
            elseif not S.setupLang and DEV.type == "tablet" and (not S.cfg.cloudActivated or not S.cfg.tabletBound) then
                if p1 == keys.backspace and #S.t2fa.input > 0 then S.t2fa.input = S.t2fa.input:sub(1, -2) render()
                elseif p1 == keys.enter and #S.t2fa.input == 6 then submitTablet2FA() render() end
            elseif not S.setupLang and not S.cfg.cloudActivated then
                local f = S.cld.focus
                if p1 == keys.backspace and #S.cld[f] > 0 then S.cld[f] = S.cld[f]:sub(1, -2) render()
                elseif p1 == keys.tab then nextCloudField() render()
                elseif p1 == keys.enter then
                    local isLast = (S.cld.tab == "login" and f == "pass") or (S.cld.tab ~= "login" and f == "pass2")
                    if isLast then doCloudSubmit() else nextCloudField() end
                    render()
                elseif p1 == keys.escape and S.cld.tab == "reset" then
                    S.cld.tab, S.cld.focus, S.cld.msg = "login", "acc", ""
                    S.cld.pass, S.cld.pass2, S.cld.code = "", "", ""
                    render()
                end
            elseif DEV.type == "tablet" and not S.cfg.tabletBound then
                if p1 == keys.backspace and #S.t2fa.input > 0 then S.t2fa.input = S.t2fa.input:sub(1, -2) render()
                elseif p1 == keys.enter and #S.t2fa.input == 6 then submitTablet2FA() render() end
            elseif S.ownerMode ~= nil then
                if p1 == keys.backspace and #S.ownerInput > 0 then S.ownerInput = S.ownerInput:sub(1, -2) render()
                elseif p1 == keys.enter then submitOwner() render()
                elseif p1 == keys.escape then
                    local wasSetup = (S.ownerMode == "setup")
                    S.ownerMode = nil
                    if wasSetup then S.cfg.localPrompted = true saveCfg() else enterAppDirect("setting") end
                    render()
                end
            elseif S.pinMode ~= nil then
                if p1 == keys.backspace and #S.pinInput > 0 then S.pinInput = S.pinInput:sub(1, -2) render()
                elseif p1 == keys.escape then cancelPin() render() end
            elseif (not S.activeAppId) and S.deskEdit and S.probe.state == nil then
                if p1 == keys.escape then
                    S.deskEdit, S.deskEditSel = false, nil
                    render()
                elseif S.deskEditSel and (p1 == keys.left or p1 == keys.up) then
                    local newIdx = AM.moveOrder(ctx, S.deskEditSel, -1)
                    if newIdx then S.deskPage = math.ceil(newIdx / 6) end
                    render()
                elseif S.deskEditSel and (p1 == keys.right or p1 == keys.down) then
                    local newIdx = AM.moveOrder(ctx, S.deskEditSel, 1)
                    if newIdx then S.deskPage = math.ceil(newIdx / 6) end
                    render()
                end
            elseif S.activeAppId and not S.appCrash then
                local app = AM.get(S.activeAppId)
                if app and type(app.onKey) == "function" then
                    local ok, chg = pcall(app.onKey, ctx, p1)
                    if not ok then S.appCrash = { id = S.activeAppId, err = tostring(chg) } render()
                    elseif chg then render() end
                end
            end
        elseif ev == "mouse_scroll" and not S.setupLang and S.cfg.cloudActivated and S.pinMode == nil and S.ownerMode == nil and S.probe.state == nil then
            if not S.activeAppId then
                S.deskPage = math.max(1, S.deskPage + p1)
                render()
            elseif not S.appCrash then
                local app = AM.get(S.activeAppId)
                if app and type(app.onScroll) == "function" then
                    local ok, chg = pcall(app.onScroll, ctx, p1)
                    if not ok then S.appCrash = { id = S.activeAppId, err = tostring(chg) } render()
                    elseif chg then render() end
                end
            end
        elseif ev == "timer" then
            if p1 == touchRelTimer and touchRelHb then
                touchRelTimer = nil
                local hb = touchRelHb
                touchRelHb = nil
                UI.clearPressed()
                executeHit(hb)
                render()
            elseif SFX.handleTimer(p1) then
                -- 非阻塞旋律步进
            elseif p1 == uiTimer then
                lastUiTick = now()
                local needDraw = false
                if UI.pressed and (now() - UI.pressed.at) > 1.8 then
                    UI.clearPressed()
                    needDraw = true
                end
                if S.otpPending and isOtp(S.pinMode) then
                    local el = now() - S.otpPending.sentAt
                    if el >= 2.5 and S.otpPending.retries < 2 then
                        S.otpPending.retries = S.otpPending.retries + 1
                        S.otpPending.sentAt = now()
                        NET.broadcastLocal({ type = "verify_otp", purpose = S.otpPending.purpose, code = S.otpPending.code })
                    elseif el >= 7.5 then
                        S.otpPending = nil
                        SFX.play("error")
                        S.pinMsg, S.pinMsgCol = tr("loc_reconn"), colors.red
                        needDraw = true
                    end
                end
                UPD.tick(ctx)
                if S.cfg.cloudActivated and S.pinMode == nil then
                    for _, app in ipairs(AM.list) do
                        if type(app.onBgTick) == "function" then pcall(app.onBgTick, ctx) end
                    end
                    if NET.httpEnabled() and type(S.cfg.cloudToken) == "string" and S.cfg.cloudToken ~= "" and (now() - S.invLastCheck) >= 15 then
                        S.invLastCheck = now()
                        pcall(http.request, DEFAULT_API .. "/flashchat/invites", nil, { Authorization = "Bearer " .. S.cfg.cloudToken })
                    end
                end
                if S.probe.state == "scanning" and now() >= S.probe.deadline then
                    S.probe.state = nil
                    S.cfg.localPrompted = true
                    saveCfg()
                    S.deskMsg, S.deskMsgUntil = tr("loc_notfound"), now() + 3.0
                    needDraw = true
                end
                if needDraw or S.probe.state == "scanning" or isOtp(S.pinMode) or (DEV.type == "tablet" and not S.cfg.tabletBound) or (S.cld.cdUntil > now())
                   or (S.deskMsg ~= nil) or (not S.activeAppId) or (S.activeAppId == "cinema") or (S.auth.status == "active" and S.activeAppId ~= "snake") then
                    if S.deskMsg and now() > S.deskMsgUntil then S.deskMsg = nil end
                    render()
                end
                uiTimer = os.startTimer(S.probe.state == "scanning" and 0.3 or (DEV.type == "tablet" and 0.5 or 1.0))
            elseif p1 == hbTimer then
                lastHbTick = now()
                heartbeat()
                hbTimer = os.startTimer(3)
            elseif S.activeAppId and not S.appCrash and not S.setupLang and S.cfg.cloudActivated and S.pinMode == nil and S.ownerMode == nil and S.probe.state == nil then
                local app = AM.get(S.activeAppId)
                if app and type(app.onTimer) == "function" then
                    local ok, chg = pcall(app.onTimer, ctx, p1)
                    if not ok then S.appCrash = { id = S.activeAppId, err = tostring(chg) } render()
                    elseif chg then render() end
                end
            end
        end
    end
end

return K
