-- ==========================================
-- Stealth OS 内置本地应用: 短信 v11.0 (/apps/sms.lua)
-- 权限：system = true, localOnly = true, authKey = "sms"
-- 特性：
--   1. 按终端电脑编号 (#ID) 收发本地局域网加密短信，对方可见你的编号并在同一聊天框内回复
--   2. 收到新短信自动触发游戏聊天栏通知 + 桌面未读角标 + 扬声器提示音（支持离线队列）
--   3. 点击任意消息即可一键复制（写入系统剪贴板 + 发送可点击复制的 MC 聊天栏消息）
--   4. 短信数据仅保存在本机 stealth_sms_v1.dat，严格不参与云端备份
-- ==========================================

local DATA_FILE   = "stealth_sms_v1.dat"
local MAX_THREADS = 30
local MAX_MSGS    = 60

local DICT = {
    en = {
        hdr_list     = " SMS",
        hdr_new      = " NEW SMS",
        empty_t      = "No SMS Yet",
        empty_s      = "Tap + NEW to text a #ID",
        btn_new      = "+ NEW SMS",
        btn_new_s    = "+ NEW",
        btn_open_c   = "OPEN CHAT",
        btn_send     = "SEND",
        btn_paste    = "PST",
        btn_del_th   = "DEL",
        btn_cfm_del  = "CFM?",
        lbl_peer_id  = "Target Terminal #ID:",
        lbl_peers    = "Active Node Terminals:",
        no_peers     = "Enter #ID above directly",
        me_tag       = "Me",
        no_msgs      = "Say hi to #%d!",
        copied_ok    = "Copied! (Check MC chat too)",
        pasted_ok    = "Pasted from clipboard",
        clip_empty   = "Clipboard is empty",
        sent_ok      = "Sent to #%d",
        toast_rx     = "SMS from #%d!",
        err_id       = "Enter valid numeric #ID!",
        err_self     = "Cannot SMS yourself!",
        err_empty    = "Type a message first!",
        err_offline  = "Local Node offline!",
        unread_badge = "%d New",
        my_id_fmt    = "My:#%d",
        hint_copy    = "Tap msg=Copy | Enter=Send"
    },
    zh_cn = {
        hdr_list     = " 短信",
        hdr_new      = " 新建短信",
        empty_t      = "还没有任何短信",
        empty_s      = "点击下方输入终端编号发信",
        btn_new      = "+ 新建短信",
        btn_new_s    = "+ 新建",
        btn_open_c   = "进入聊天框",
        btn_send     = "发",
        btn_paste    = "粘",
        btn_del_th   = "删",
        btn_cfm_del  = "确认?",
        lbl_peer_id  = "输入对方电脑编号 (#ID):",
        lbl_peers    = "本服已注册终端 (点选直达):",
        no_peers     = "可在上方直接输入数字编号",
        me_tag       = "我",
        no_msgs      = "给终端 #%d 发条消息吧",
        copied_ok    = "已复制！(聊天栏也可点选复制)",
        pasted_ok    = "已粘贴剪贴板内容",
        clip_empty   = "系统剪贴板为空",
        sent_ok      = "已发给 #%d",
        toast_rx     = "收到 #%d 的新短信！",
        err_id       = "请输入有效的数字电脑编号！",
        err_self     = "不能给自己发短信！",
        err_empty    = "请先输入短信内容！",
        err_offline  = "未连接到本地服务端！",
        unread_badge = "%d条未读",
        my_id_fmt    = "本机:#%d",
        hint_copy    = "点消息可复制 | 回车发送"
    },
    zh_hk = {
        hdr_list     = " 訊息",
        hdr_new      = " 新增訊息",
        empty_t      = "尚未有任何訊息",
        empty_s      = "點擊下方輸入終端編號發訊",
        btn_new      = "+ 新增訊息",
        btn_new_s    = "+ 新增",
        btn_open_c   = "進入聊天室",
        btn_send     = "發",
        btn_paste    = "貼",
        btn_del_th   = "刪",
        btn_cfm_del  = "確認?",
        lbl_peer_id  = "輸入對方電腦編號 (#ID):",
        lbl_peers    = "本服已註冊終端 (點選直達):",
        no_peers     = "可於上方直接輸入數字編號",
        me_tag       = "我",
        no_msgs      = "向終端 #%d 發送訊息吧",
        copied_ok    = "已複製！(聊天欄亦可點擊複製)",
        pasted_ok    = "已貼上剪貼簿內容",
        clip_empty   = "系統剪貼簿為空",
        sent_ok      = "已傳送至 #%d",
        toast_rx     = "收到 #%d 的新訊息！",
        err_id       = "請輸入有效的數字電腦編號！",
        err_self     = "不能向自己發送訊息！",
        err_empty    = "請先輸入訊息內容！",
        err_offline  = "未連線至本機伺服器！",
        unread_badge = "%d則未讀",
        my_id_fmt    = "本機:#%d",
        hint_copy    = "點訊息可複製 | Enter傳送"
    }
}

local st = {
    view = "list",        -- "list" | "new" | "chat"
    threads = {},         -- [peerIdStr] = { id=num, owner="...", unread=0, lastTs=0, msgs={ { id, from, text, ts } } }
    loaded = false,
    page = 1,
    peerPage = 1,
    peers = {},           -- active devices from server: { { id, owner }, ... }
    selPeerId = nil,      -- numeric peer ID
    newInput = "",
    chatInput = "",
    scroll = 0,
    autoBottom = true,
    cfmDelUntil = 0,
    isOpen = false,
    status = { ok = true, msg = "" }
}

local function L(ctx, key, ...)
    local tbl = DICT[ctx.cfg.lang] or DICT.zh_cn
    local s = tbl[key] or DICT.en[key] or key
    if select("#", ...) > 0 then return string.format(s, ...) end
    return s
end

local function saveLocal()
    local f = fs.open(DATA_FILE, "w")
    if f then
        f.write(textutils.serialize({ ver = 1, threads = st.threads }))
        f.close()
    end
end

local function loadLocal()
    if st.loaded then return end
    st.loaded = true
    if fs.exists(DATA_FILE) then
        local f = fs.open(DATA_FILE, "r")
        if f then
            local raw = f.readAll() f.close()
            local ok, t = pcall(textutils.unserialize, raw)
            if ok and type(t) == "table" and type(t.threads) == "table" then
                st.threads = t.threads
            end
        end
    end
end

local function ensureThread(peerId, ownerName)
    loadLocal()
    local key = tostring(peerId)
    local th = st.threads[key]
    if not th then
        th = { id = tonumber(peerId) or 0, owner = ownerName or "", unread = 0, lastTs = 0, msgs = {} }
        st.threads[key] = th
    elseif type(ownerName) == "string" and ownerName ~= "" then
        th.owner = ownerName
    end
    return th
end

local function totalUnread()
    loadLocal()
    local n = 0
    for _, th in pairs(st.threads) do
        n = n + (tonumber(th.unread) or 0)
    end
    return n
end

local function sortedThreads()
    loadLocal()
    local arr = {}
    for _, th in pairs(st.threads) do
        table.insert(arr, th)
    end
    table.sort(arr, function(a, b)
        return (tonumber(a.lastTs) or 0) > (tonumber(b.lastTs) or 0)
    end)
    return arr
end

local function playPing(ctx)
    if ctx and ctx.playSfx then ctx.playSfx("sms") return end
    local spk = peripheral.find("speaker")
    if spk and type(spk.playNote) == "function" then pcall(spk.playNote, "pling", 0.6, 16) end
end

local function fmtTimeShort(ts)
    ts = tonumber(ts)
    if not ts or ts <= 0 then return "" end
    local ok, s = pcall(os.date, "%H:%M", math.floor(ts))
    return (ok and type(s) == "string") and s or ""
end

local function appendMsg(peerId, ownerName, fromId, text, ts, msgId, markUnread)
    local th = ensureThread(peerId, ownerName)
    if msgId then
        for _, m in ipairs(th.msgs) do
            if m.id == msgId then return false end
        end
    end
    table.insert(th.msgs, {
        id = msgId or (tostring(os.epoch("utc")) .. "_" .. tostring(math.random(100, 999))),
        from = tonumber(fromId) or 0,
        text = tostring(text or ""),
        ts = tonumber(ts) or math.floor(os.epoch("utc") / 1000)
    })
    while #th.msgs > MAX_MSGS do table.remove(th.msgs, 1) end
    th.lastTs = tonumber(ts) or math.floor(os.epoch("utc") / 1000)
    if markUnread then
        th.unread = (tonumber(th.unread) or 0) + 1
    end
    saveLocal()
    return true
end

local function openChatThread(peerId, ownerName)
    local th = ensureThread(peerId, ownerName)
    th.unread = 0
    saveLocal()
    st.selPeerId = tonumber(peerId)
    st.chatInput = ""
    st.autoBottom = true
    st.cfmDelUntil = 0
    st.view = "chat"
    st.status = { ok = true, msg = "" }
end

local function sendSms(ctx)
    local txt = st.chatInput:match("^%s*(.-)%s*$")
    if txt == "" then
        st.status = { ok = false, msg = L(ctx, "err_empty") }
        return
    end
    if ctx.auth.status ~= "active" then
        st.status = { ok = false, msg = L(ctx, "err_offline") }
        return
    end
    local pid = tonumber(st.selPeerId)
    if not pid then return end
    local mid = tostring(os.getComputerID()) .. "_" .. tostring(os.epoch("utc")) .. "_" .. tostring(math.random(100, 999))
    local nowTs = math.floor(ctx.now())
    appendMsg(pid, nil, os.getComputerID(), txt, nowTs, mid, false)
    st.chatInput = ""
    st.autoBottom = true
    ctx.net.send({
        type = "sms_send",
        to = pid,
        text = txt,
        msgId = mid,
        ts = nowTs
    })
    st.status = { ok = true, msg = L(ctx, "sent_ok", pid) }
end

local function copyMessage(ctx, text)
    if type(text) ~= "string" or text == "" then return end
    if ctx.setClipboard then ctx.setClipboard(text) end
    if ctx.auth.status == "active" then
        ctx.net.send({ type = "sms_copy_chat", text = text })
    end
    st.status = { ok = true, msg = L(ctx, "copied_ok") }
end

-- ================= [界面 1：短信会话列表] =================

local function renderList(ctx)
    local ui = ctx.ui
    local b, w, h = ui.buf, ui.w, ui.h
    local cardW = w - 2

    ui.header(ctx, L(ctx, "hdr_list") .. " #" .. tostring(os.getComputerID()), colors.green, colors.white, true)

    local list = sortedThreads()
    local per = 4
    local totPages = math.max(1, math.ceil(#list / per))
    if st.page > totPages then st.page = totPages end
    if st.page < 1 then st.page = 1 end

    if #list == 0 then
        ui.card(2, 4, cardW, 5, colors.lime, colors.gray)
        b.setBackgroundColor(colors.gray)
        b.setCursorPos(4, 5) b.setTextColor(colors.white)     b.write(ui.clip(L(ctx, "empty_t"), cardW - 3))
        b.setCursorPos(4, 7) b.setTextColor(colors.lightGray) b.write(ui.clip(L(ctx, "empty_s"), cardW - 3))
        b.setBackgroundColor(colors.black)

        ui.btn(2, 11, ui.center(L(ctx, "btn_new"), cardW), colors.lime, colors.black, "sms_open_new", nil)
    else
        local s = (st.page - 1) * per + 1
        local e = math.min(#list, st.page * per)
        for i = s, e do
            local th = list[i]
            local y = 3 + (i - s) * 3
            local hasUnr = (tonumber(th.unread) or 0) > 0
            local stripe = hasUnr and colors.yellow or colors.lime

            ui.card(2, y, cardW, 2, stripe, colors.gray)
            b.setBackgroundColor(colors.gray)

            local lastMsg = th.msgs[#th.msgs]
            local rightTxt = hasUnr and (" " .. tostring(th.unread) .. " ") or fmtTimeShort(th.lastTs)
            local rw = ui.ulen(rightTxt)
            local nameStr = "#" .. tostring(th.id)
            if th.owner and th.owner ~= "" then nameStr = nameStr .. " " .. th.owner end

            b.setCursorPos(4, y) b.setTextColor(hasUnr and colors.yellow or colors.white)
            b.write(ui.clip(nameStr, math.max(3, cardW - 4 - rw)))
            if hasUnr then
                b.setCursorPos(w - rw, y) b.setBackgroundColor(colors.red) b.setTextColor(colors.white) b.write(rightTxt)
                b.setBackgroundColor(colors.gray)
            elseif rightTxt ~= "" then
                b.setCursorPos(w - rw, y) b.setTextColor(colors.lightGray) b.write(rightTxt)
            end

            local preview = lastMsg and tostring(lastMsg.text or "") or ""
            if lastMsg and lastMsg.from == os.getComputerID() then
                preview = L(ctx, "me_tag") .. ": " .. preview
            end
            b.setCursorPos(4, y + 1) b.setTextColor(hasUnr and colors.white or colors.lightGray)
            b.write(ui.clip(preview, cardW - 3))
            b.setBackgroundColor(colors.black)

            ui.addHit(2, w - 1, y, y + 1, "sms_open_th", th.id)
        end

        if totPages > 1 then
            local nl = " " .. L(ctx, "btn_new_s") .. " "
            ui.btn(2, 16, nl, colors.lime, colors.black, "sms_open_new", nil)
            local pg = string.format("%d/%d", st.page, totPages)
            ui.btn(w - 2, 16, ">", st.page < totPages and colors.lightBlue or colors.gray, colors.black, "sms_next", nil)
            b.setCursorPos(w - 3 - #pg, 16) b.setTextColor(colors.white) b.write(pg)
            ui.btn(w - 5 - #pg, 16, "<", st.page > 1 and colors.lightBlue or colors.gray, colors.black, "sms_prev", nil)
        else
            ui.btn(2, 16, ui.center(L(ctx, "btn_new"), cardW), colors.lime, colors.black, "sms_open_new", nil)
        end
    end

    if st.status.msg ~= "" then
        b.setCursorPos(2, 18) b.setTextColor(st.status.ok and colors.lime or colors.red)
        b.write(ui.clip(st.status.msg, cardW))
    end

    ui.footerBar(colors.gray)
    ui.btn(1, h, " " .. ctx.tr("home") .. " ", colors.red, colors.white, "sys_go_home", nil)
    local myLbl = L(ctx, "my_id_fmt", os.getComputerID())
    b.setCursorPos(w - ui.ulen(myLbl), h) b.setBackgroundColor(colors.gray) b.setTextColor(colors.cyan) b.write(myLbl)
    b.setBackgroundColor(colors.black)
end

-- ================= [界面 2：新建短信（输入电脑编号或点选本服终端）] =================

local function renderNew(ctx)
    local ui = ctx.ui
    local b, w, h = ui.buf, ui.w, ui.h
    local cardW = w - 2

    ui.header(ctx, L(ctx, "hdr_new"), colors.cyan, colors.black, true)

    b.setCursorPos(2, 3) b.setTextColor(colors.yellow) b.write(ui.clip(L(ctx, "lbl_peer_id"), cardW))

    local clrLbl = " " .. ctx.tr("clr") .. " "
    local cw = ui.ulen(clrLbl)
    local boxW = cardW - cw - 1
    local show = " #" .. st.newInput .. "_"
    b.setCursorPos(2, 4) b.setBackgroundColor(colors.blue) b.setTextColor(colors.white)
    b.write(show .. string.rep(" ", math.max(0, boxW - #show)))
    b.setBackgroundColor(colors.black)
    ui.btn(2 + boxW + 1, 4, clrLbl, colors.orange, colors.black, "sms_new_clr", nil)

    ui.btn(2, 6, ui.center(L(ctx, "btn_open_c"), cardW), (#st.newInput > 0) and colors.lime or colors.gray, (#st.newInput > 0) and colors.black or colors.lightGray, "sms_new_go", nil)

    -- 已注册终端列表（方便直接点选）
    b.setCursorPos(2, 8) b.setTextColor(colors.lightBlue) b.write(ui.clip(L(ctx, "lbl_peers"), cardW))
    local filteredPeers = {}
    local myId = os.getComputerID()
    for _, pr in ipairs(st.peers) do
        if tonumber(pr.id) ~= myId then table.insert(filteredPeers, pr) end
    end

    if #filteredPeers == 0 then
        b.setCursorPos(2, 10) b.setTextColor(colors.lightGray) b.write(ui.clip(L(ctx, "no_peers"), cardW))
    else
        local per = 7
        local totP = math.max(1, math.ceil(#filteredPeers / per))
        if st.peerPage > totP then st.peerPage = totP end
        if st.peerPage < 1 then st.peerPage = 1 end
        local s = (st.peerPage - 1) * per + 1
        local e = math.min(#filteredPeers, st.peerPage * per)
        for i = s, e do
            local pr = filteredPeers[i]
            local y = 9 + (i - s)
            local rowBg = ((i - s) % 2 == 0) and colors.gray or colors.black
            b.setCursorPos(2, y) b.setBackgroundColor(colors.lime) b.write(" ")
            b.setBackgroundColor(rowBg) b.write(string.rep(" ", cardW - 1))
            b.setCursorPos(4, y) b.setTextColor(colors.yellow) b.write("#" .. tostring(pr.id) .. " ")
            b.setTextColor(colors.white) b.write(ui.clip(tostring(pr.owner or ""), cardW - 5 - #tostring(pr.id)))
            b.setBackgroundColor(colors.black)
            ui.addHit(2, w - 1, y, y, "sms_pick_peer", pr)
        end
    end

    if st.status.msg ~= "" then
        b.setCursorPos(2, 18) b.setTextColor(st.status.ok and colors.lime or colors.red)
        b.write(ui.clip(st.status.msg, cardW))
    end

    ui.footerBar(colors.gray)
    ui.btn(1, h, " " .. ctx.tr("back") .. " ", colors.red, colors.white, "sms_back_list", nil)
    local hl = " " .. ctx.tr("home") .. " "
    ui.btn(w - ui.ulen(hl) + 1, h, hl, colors.blue, colors.white, "sys_go_home", nil)
end

-- ================= [界面 3：同一聊天框对话视图（支持回复与点选复制）] =================

local function renderChat(ctx)
    local ui = ctx.ui
    local b, w, h = ui.buf, ui.w, ui.h
    local cardW = w - 2
    local pid = tonumber(st.selPeerId)
    if not pid then st.view = "list" return end
    local th = ensureThread(pid, nil)
    th.unread = 0

    local titleStr = " #" .. tostring(pid) .. ((th.owner and th.owner ~= "") and (" " .. th.owner) or "")
    ui.header(ctx, titleStr, colors.green, colors.white, true)

    -- 构造带消息 ID/正文引用的行列表，点击任意消息行即可复制该条消息！
    local lines = {}
    local myId = os.getComputerID()
    for _, m in ipairs(th.msgs) do
        local isMe = (tonumber(m.from) == myId)
        local senderTag = isMe and L(ctx, "me_tag") or ("#" .. tostring(m.from))
        local tm = fmtTimeShort(m.ts)
        table.insert(lines, {
            hdr = true,
            left = senderTag,
            right = tm,
            col = isMe and colors.cyan or colors.yellow,
            copyText = m.text
        })
        local wrapped = {}
        ui.pushWrapped(wrapped, " ", tostring(m.text or ""), isMe and colors.white or colors.lime, cardW - 1)
        for _, wl in ipairs(wrapped) do
            table.insert(lines, {
                hdr = false,
                text = wl.text,
                col = wl.color,
                bg = isMe and colors.gray or colors.brown,
                copyText = m.text
            })
        end
    end

    local viewTop, viewH = 2, 13 -- Rows 2..14
    local maxScroll = math.max(0, #lines - viewH)
    if st.autoBottom then
        st.scroll = maxScroll
    else
        st.scroll = math.max(0, math.min(maxScroll, st.scroll))
    end

    if #lines == 0 then
        b.setCursorPos(2, 7) b.setTextColor(colors.lightGray)
        b.write(ui.center(L(ctx, "no_msgs", pid), cardW))
    else
        for r = 0, viewH - 1 do
            local row = lines[st.scroll + r + 1]
            if not row then break end
            local sy = viewTop + r
            if row.hdr then
                b.setCursorPos(2, sy) b.setBackgroundColor(colors.black)
                b.setTextColor(row.col) b.write(ui.clip(row.left, cardW - #row.right - 1))
                if row.right ~= "" then
                    b.setCursorPos(w - #row.right, sy) b.setTextColor(colors.lightGray) b.write(row.right)
                end
            else
                b.setCursorPos(2, sy) b.setBackgroundColor(row.bg or colors.gray) b.setTextColor(row.col)
                local txt = ui.clip(row.text, cardW)
                b.write(txt .. string.rep(" ", math.max(0, cardW - ui.ulen(txt))))
                b.setBackgroundColor(colors.black)
            end
            if row.copyText and row.copyText ~= "" then
                ui.addHit(2, w - 1, sy, sy, "sms_copy", row.copyText)
            end
        end
    end

    -- Row 16: 回复输入框 + [粘] + [发]
    local sndLbl = " " .. L(ctx, "btn_send") .. " "
    local pstLbl = " " .. L(ctx, "btn_paste") .. " "
    local sw, pw = ui.ulen(sndLbl), ui.ulen(pstLbl)
    local boxW = math.max(4, cardW - sw - pw - 2)
    local show = " " .. st.chatInput .. "_"
    local chs = ui.uchars(show)
    if #chs > boxW then show = ".." .. table.concat(chs, "", #chs - (boxW - 3), #chs) end
    b.setCursorPos(2, 16) b.setBackgroundColor(colors.blue) b.setTextColor(colors.white)
    b.write(show .. string.rep(" ", math.max(0, boxW - ui.ulen(show))))
    b.setBackgroundColor(colors.black)

    ui.btn(2 + boxW + 1,      16, pstLbl, colors.orange, colors.black, "sms_paste", nil)
    ui.btn(2 + boxW + pw + 2, 16, sndLbl, (#st.chatInput > 0) and colors.lime or colors.gray, (#st.chatInput > 0) and colors.black or colors.lightGray, "sms_send", nil)

    -- Row 18: 提示 / 状态
    b.setCursorPos(2, 18) b.setTextColor(st.status.ok and colors.lightGray or colors.red)
    b.write(ui.clip(st.status.msg ~= "" and st.status.msg or L(ctx, "hint_copy"), cardW))

    -- Row 20: 返回 | ▲ ▼ 滚屏 | 删会话 | 主页
    ui.footerBar(colors.gray)
    local bl = " " .. ctx.tr("back") .. " "
    local cfm = ctx.now() <= st.cfmDelUntil
    local dl = " " .. L(ctx, cfm and "btn_cfm_del" or "btn_del_th") .. " "
    ui.btn(1, h, bl, colors.red, colors.white, "sms_back_list", nil)
    ui.btn(w - ui.ulen(dl) + 1, h, dl, cfm and colors.yellow or colors.orange, colors.black, "sms_del_th", pid)

    if maxScroll > 0 then
        local lx = ui.ulen(bl) + 2
        local rx = w - ui.ulen(dl) - 1
        if rx - lx + 1 >= 7 then
            local mx = lx + math.floor(((rx - lx + 1) - 7) / 2)
            ui.btn(mx,     h, " ▲ ", st.scroll > 0 and colors.lightBlue or colors.black, st.scroll > 0 and colors.black or colors.gray, "sms_sc_up", nil)
            ui.btn(mx + 4, h, " ▼ ", st.scroll < maxScroll and colors.lightBlue or colors.black, st.scroll < maxScroll and colors.black or colors.gray, "sms_sc_dn", nil)
        end
    end
end

return {
    id = "sms",
    version = "11.0.0",
    order = 45,
    system = true,
    localOnly = true,
    authKey = "sms",
    author = "StealthOS",
    icon = { glyph = "SMS", bg = colors.green, iconFg = colors.white, titleFg = colors.white, subFg = colors.lime },
    title = function(ctx) return ctx.tr("app_sms") end,
    subtitle = function(ctx) return ctx.tr("sub_sms") end,
    description = function(ctx) return ctx.tr("desc_sms") end,
    badge = function(ctx)
        local n = totalUnread()
        if n > 0 then return L(ctx, "unread_badge", n), colors.yellow end
        return nil, nil
    end,
    serverMode = function() return "desktop", nil end,
    onOpen = function(ctx)
        loadLocal()
        st.isOpen = true
        st.view = "list"
        st.selPeerId = nil
        st.cfmDelUntil = 0
        st.status = { ok = true, msg = "" }
        if ctx.auth.status == "active" then
            ctx.net.send({ type = "sms_pull" })
            ctx.net.send({ type = "sms_peers" })
        end
    end,
    onClose = function()
        st.isOpen = false
    end,
    onPacket = function(ctx, p)
        if p.type == "sms_rx" then
            local fromId = tonumber(p.from)
            if not fromId then return end
            local viewing = st.isOpen and (st.view == "chat") and (tonumber(st.selPeerId) == fromId)
            local added = appendMsg(fromId, p.fromOwner, fromId, p.text, p.ts, p.msgId, not viewing)
            if p.msgId and ctx.auth.status == "active" then
                ctx.net.send({ type = "sms_ack", msgId = p.msgId })
            end
            if added then
                if viewing then
                    st.autoBottom = true
                else
                    if ctx.toast then ctx.toast(L(ctx, "toast_rx", fromId)) end
                end
                playPing(ctx)
            end
        elseif p.type == "sms_send_res" then
            if not p.ok then
                st.status = { ok = false, msg = tostring(p.msg or "Send failed") }
            end
        elseif p.type == "sms_peers_res" and type(p.peers) == "table" then
            st.peers = p.peers
        end
    end,
    render = function(ctx)
        loadLocal()
        if st.view == "new" then renderNew(ctx)
        elseif st.view == "chat" then renderChat(ctx)
        else renderList(ctx) end
    end,
    onClick = function(ctx, hb)
        local k, v = hb.kind, hb.val
        if k == "sms_open_new" then
            st.view = "new"
            st.newInput = ""
            st.peerPage = 1
            st.status = { ok = true, msg = "" }
            if ctx.auth.status == "active" then ctx.net.send({ type = "sms_peers" }) end
            return true
        elseif k == "sms_new_clr" then st.newInput = "" return true
        elseif k == "sms_new_go" then
            local pid = tonumber(st.newInput)
            if not pid or pid < 0 then st.status = { ok = false, msg = L(ctx, "err_id") } return true end
            if pid == os.getComputerID() then st.status = { ok = false, msg = L(ctx, "err_self") } return true end
            local own = ""
            for _, pr in ipairs(st.peers) do if tonumber(pr.id) == pid then own = pr.owner or "" break end end
            openChatThread(pid, own)
            return true
        elseif k == "sms_pick_peer" then
            openChatThread(tonumber(v.id), v.owner)
            return true
        elseif k == "sms_open_th" then
            openChatThread(tonumber(v), nil)
            return true
        elseif k == "sms_back_list" then
            st.view = "list"
            st.selPeerId = nil
            st.status = { ok = true, msg = "" }
            return true
        elseif k == "sms_prev" then st.page = math.max(1, st.page - 1) return true
        elseif k == "sms_next" then st.page = st.page + 1 return true
        elseif k == "sms_sc_up" then st.autoBottom = false st.scroll = math.max(0, st.scroll - 5) return true
        elseif k == "sms_sc_dn" then st.scroll = st.scroll + 5 return true
        elseif k == "sms_copy" then copyMessage(ctx, v) return true
        elseif k == "sms_paste" then
            local clip = ctx.getClipboard and ctx.getClipboard() or ""
            if clip == "" then
                st.status = { ok = false, msg = L(ctx, "clip_empty") }
            else
                local clean = clip:gsub("[\r\n]+", " ")
                local curChs = ctx.ui.uchars(st.chatInput)
                local addChs = ctx.ui.uchars(clean)
                local space = math.max(0, 120 - #curChs)
                if space > 0 then
                    st.chatInput = st.chatInput .. table.concat(addChs, "", 1, math.min(#addChs, space))
                end
                st.status = { ok = true, msg = L(ctx, "pasted_ok") }
            end
            return true
        elseif k == "sms_send" then sendSms(ctx) return true
        elseif k == "sms_del_th" then
            if ctx.now() > st.cfmDelUntil then
                st.cfmDelUntil = ctx.now() + 3.0
                st.status = { ok = false, msg = L(ctx, "btn_cfm_del") }
            else
                st.threads[tostring(v)] = nil
                saveLocal()
                st.selPeerId = nil
                st.cfmDelUntil = 0
                st.view = "list"
                st.status = { ok = true, msg = "" }
            end
            return true
        end
        return false
    end,
    onChar = function(ctx, ch)
        if type(ch) ~= "string" or #ch < 1 then return false end
        local b1 = ch:byte(1)
        if not b1 or b1 < 32 then return false end
        if st.view == "new" then
            if ch:match("^%d$") and #st.newInput < 8 then
                st.newInput = st.newInput .. ch
                st.status = { ok = true, msg = "" }
                return true
            end
        elseif st.view == "chat" then
            if ctx.ui.ulen(st.chatInput) < 120 then
                st.chatInput = st.chatInput .. ch
                return true
            end
        end
        return false
    end,
    onKey = function(ctx, key)
        if st.view == "new" then
            if key == keys.backspace and #st.newInput > 0 then st.newInput = st.newInput:sub(1, -2) return true
            elseif key == keys.enter then
                local pid = tonumber(st.newInput)
                if not pid or pid < 0 then st.status = { ok = false, msg = L(ctx, "err_id") } return true end
                if pid == os.getComputerID() then st.status = { ok = false, msg = L(ctx, "err_self") } return true end
                openChatThread(pid, "")
                return true
            elseif key == keys.escape then st.view = "list" return true end
        elseif st.view == "chat" then
            if key == keys.backspace and #st.chatInput > 0 then
                local chs = ctx.ui.uchars(st.chatInput)
                if #chs > 0 then table.remove(chs) st.chatInput = table.concat(chs) end
                return true
            elseif key == keys.enter then sendSms(ctx) return true
            elseif key == keys.up then st.autoBottom = false st.scroll = math.max(0, st.scroll - 1) return true
            elseif key == keys.down then st.scroll = st.scroll + 1 return true
            elseif key == keys.escape then st.view = "list" st.selPeerId = nil return true end
        end
        return false
    end,
    onScroll = function(_, dir)
        if st.view == "chat" then
            st.autoBottom = false
            st.scroll = math.max(0, st.scroll + dir * 2)
            return true
        elseif st.view == "new" then
            st.peerPage = math.max(1, st.peerPage + dir)
            return true
        else
            st.page = math.max(1, st.page + dir)
            return true
        end
    end
}
