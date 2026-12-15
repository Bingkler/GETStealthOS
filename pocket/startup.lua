-- ==========================================
-- Stealth OS v10.13.0 引导程序 (Bootloader)
-- 内核位于 /sys/，应用插件位于 /apps/
-- ==========================================

package.path = "/?.lua;/?/init.lua;" .. (package.path or "")

local ok, err = pcall(function()
    local kernel = require("sys.kernel")
    kernel.boot()
end)

if not ok then
    term.setBackgroundColor(colors.black)
    term.clear()
    term.setCursorPos(1, 1)
    term.setTextColor(colors.red)
    print("=== STEALTH OS PANIC ===")
    term.setTextColor(colors.white)
    print(tostring(err))
    term.setTextColor(colors.yellow)
    print("")
    print("Press any key for shell...")
    os.pullEvent("key")
end
