--[[
SubViewer V4.2 — DaVinci Resolve 零依赖实时字幕看板（原生 Lua 版）

特点：
  1. 基于达芬奇内置 Lua 引擎运行，电脑无需安装 Python 或任何第三方环境，下载即用。
  2. 左上角时间线标题自适应撑满防遮挡；上方预览看板固定为「列表字号 + 5px」，随字数自动单行/多行伸缩。
  3. 搜索栏实时显示匹配数量（如 2 / 5），带「◀ / ▶」上下处跳转按钮，并与 ResolveSubHotkeys.exe 的
     「上一条 / 下一条」快捷键实时同步（无论焦点在搜索框、下方字幕列表还是达芬奇检查器，均同步响应！）。
  4. 内置零 Python 依赖的「补齐空隙」功能（支持勾选是否备份旧时间线并自动记忆）。
]]

-- ─────────────── 连接 DaVinci Resolve 与 UIManager ───────────────

local res = resolve
if not res and Resolve then
    pcall(function() res = Resolve() end)
end
if not res and bmd and bmd.scriptapp then
    pcall(function() res = bmd.scriptapp("Resolve") end)
end
if not res then
    print("无法连接 DaVinci Resolve，请从 Workspace -> Scripts -> Utility 菜单启动")
    return
end

local fu_app = fusion or fu or res:Fusion()
local ui = fu_app.UIManager
local disp = bmd.UIDispatcher(ui)
local is_win = (package.config:sub(1, 1) == "\\")

-- ─────────────── 路径与持久化配置 ───────────────

local function get_script_dir()
    local info = debug.getinfo(1, "S")
    local src = info and info.source or ""
    if src:sub(1, 1) == "@" then
        src = src:sub(2)
    end
    local dir = src:match("^(.*[/\\])")
    return dir or ""
end

local SCRIPT_DIR = get_script_dir()

local function get_temp_dir()
    local t = os.getenv("TEMP") or os.getenv("TMP")
    if t and t ~= "" then return t end
    if is_win then
        local up = os.getenv("USERPROFILE") or "."
        return up .. "\\AppData\\Local\\Temp"
    end
    return "/tmp"
end

local TEMP_DIR = get_temp_dir()
local SEP = is_win and "\\" or "/"
local IPC_FILE_PATH = TEMP_DIR .. SEP .. "resolve_subviewer_ipc.txt"

local function get_config_file()
    if is_win then
        local appdata = os.getenv("APPDATA") or os.getenv("USERPROFILE") or "."
        local dir = appdata .. "\\SubEditor"
        return dir, dir .. "\\subviewer_v41.cfg"
    else
        local home = os.getenv("HOME") or "."
        local dir = home .. "/SubEditor"
        return dir, dir .. "/subviewer_v41.cfg"
    end
end

local cfg = {
    list_font_size = 15,
    backup_old_timeline = true,
}

local function load_config()
    local _, path = get_config_file()
    local f = io.open(path, "r")
    if not f then return end
    for line in f:lines() do
        local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
        if k == "list_font_size" then
            local n = tonumber(v)
            if n then
                cfg.list_font_size = math.max(11, math.min(26, math.floor(n)))
            end
        elseif k == "backup_old_timeline" then
            cfg.backup_old_timeline = (v ~= "0" and v ~= "false")
        end
    end
    f:close()
end

local function save_config()
    local dir, path = get_config_file()
    local f = io.open(path, "w")
    if not f then
        if is_win then
            pcall(function() os.execute('mkdir "' .. dir .. '" >nul 2>nul') end)
        else
            pcall(function() os.execute('mkdir -p "' .. dir .. '" >/dev/null 2>&1') end)
        end
        f = io.open(path, "w")
    end
    if f then
        f:write("list_font_size=" .. tostring(cfg.list_font_size) .. "\n")
        f:write("backup_old_timeline=" .. (cfg.backup_old_timeline and "1" or "0") .. "\n")
        f:close()
    end
end

load_config()

-- ─────────────── 联动 ResolveSubHotkeys.exe 与无黑框进程调用 ───────────────

local function file_exists(p)
    if not p or p == "" then return false end
    local f = io.open(p, "rb")
    if f then f:close(); return true end
    return false
end

local function find_hotkey_exe()
    if not is_win then return nil end
    local candidates = {
        SCRIPT_DIR .. "ResolveSubHotkeys.exe",
    }
    local appdata = os.getenv("APPDATA")
    if appdata then
        table.insert(candidates, appdata .. "\\Blackmagic Design\\DaVinci Resolve\\Support\\Fusion\\Scripts\\Utility\\ResolveSubHotkeys.exe")
        table.insert(candidates, appdata .. "\\SubEditor\\ResolveSubHotkeys.exe")
    end
    for _, p in ipairs(candidates) do
        if file_exists(p) then
            return p
        end
    end
    return nil
end

local _shell32_ffi = nil
local _kernel32_ffi = nil
local _ffi_mod = nil
do
    local ok_ffi, ffi = pcall(require, "ffi")
    if ok_ffi and ffi and is_win then
        pcall(function()
            ffi.cdef[[
                int MultiByteToWideChar(unsigned int CodePage, unsigned long dwFlags, const char* lpMultiByteStr, int cbMultiByte, wchar_t* lpWideCharStr, int cchWideChar);
                void* ShellExecuteW(void* hwnd, const wchar_t* lpOperation, const wchar_t* lpFile, const wchar_t* lpParameters, const wchar_t* lpDirectory, int nShowCmd);
                void Sleep(unsigned long dwMilliseconds);
            ]]
            _shell32_ffi = ffi.load("shell32")
            _kernel32_ffi = ffi.load("kernel32")
            _ffi_mod = ffi
        end)
    end
end

local function sleep_ms(ms)
    if _kernel32_ffi then
        pcall(function() _kernel32_ffi.Sleep(ms) end)
    elseif bmd and bmd.wait then
        pcall(function() bmd.wait(ms / 1000.0) end)
    end
end

local function launch_exe_no_console(exe_path, args_str, show_cmd)
    if not exe_path then return false end
    local nshow = show_cmd or 1
    if _shell32_ffi and _ffi_mod then
        local ok_call = pcall(function()
            local function to_wide(s)
                if not s then return nil end
                local len = _ffi_mod.C.MultiByteToWideChar(65001, 0, s, -1, nil, 0)
                local buf = _ffi_mod.new("wchar_t[?]", len)
                _ffi_mod.C.MultiByteToWideChar(65001, 0, s, -1, buf, len)
                return buf
            end
            local dir = exe_path:match("^(.*[/\\])") or ""
            _shell32_ffi.ShellExecuteW(nil, to_wide("open"), to_wide(exe_path), to_wide(args_str or ""), to_wide(dir), nshow)
        end)
        if ok_call then return true end
    end
    pcall(function()
        os.execute('start "" "' .. exe_path .. '" ' .. (args_str or ""))
    end)
    return true
end

local HOTKEY_EXE_PATH = find_hotkey_exe()
if HOTKEY_EXE_PATH then
    launch_exe_no_console(HOTKEY_EXE_PATH, "--from-resolve", 0)
end

-- 读取 ResolveSubHotkeys.ini 中的上下条快捷键名称用于按钮提示展示
local hk_display_next = "Enter"
local hk_display_prev = "Shift+Enter"

local function read_hotkey_ini_labels()
    local exe_p = find_hotkey_exe()
    if not exe_p then return end
    local ini_p = exe_p:gsub("ResolveSubHotkeys%.exe$", "ResolveSubHotkeys.ini")
    local f = io.open(ini_p, "rb")
    if not f then return end
    local raw = f:read("*a")
    f:close()
    if not raw or #raw == 0 then return end

    -- WritePrivateProfileStringW 可能保存为 UTF-16LE 或 ANSI/UTF-8，剔除 \0 后直接匹配 ASCII 键名
    local clean = raw:gsub("%z", "")
    local nx = clean:match("[Nn]ext%s*=%s*([^\r\n]+)")
    local pv = clean:match("[Pp]rev%s*=%s*([^\r\n]+)")
    if nx and nx:match("%S") then hk_display_next = nx:match("^%s*(.-)%s*$") end
    if pv and pv:match("%S") then hk_display_prev = pv:match("^%s*(.-)%s*$") end
end

read_hotkey_ini_labels()

-- ─────────────── 时码换算与文本宽度自适应行数估算 ───────────────

local function round_int(x)
    return math.floor((tonumber(x) or 0) + 0.5)
end

local function to_display(frames, fps_val)
    local fps_int = math.max(1, round_int(fps_val or 24))
    local f = math.max(0, math.floor(tonumber(frames) or 0))
    local ff = f % fps_int
    local s = math.floor(f / fps_int)
    local hh = math.floor(s / 3600)
    local mm = math.floor((s % 3600) / 60)
    local ss = s % 60
    return string.format("%02d:%02d:%02d:%02d", hh, mm, ss, ff)
end

local function tc_to_frames(tc_str, fps_val)
    if not tc_str or tc_str == "" then return nil end
    local s = tostring(tc_str)
    local is_df = (s:find(";", 1, true) ~= nil)
    local h, m, sec, f = s:match("^(%d+)[:;](%d+)[:;](%d+)[:;](%d+)$")
    if not h then return nil end
    local hh, mm, ss, ff = tonumber(h), tonumber(m), tonumber(sec), tonumber(f)
    local fps_int = math.max(1, round_int(fps_val or 24))
    local total = ((hh * 3600 + mm * 60 + ss) * fps_int) + ff
    if is_df and (fps_int == 30 or fps_int == 60) then
        local drop = (fps_int == 30) and 2 or 4
        local total_min = hh * 60 + mm
        total = total - drop * (total_min - math.floor(total_min / 10))
    end
    return total
end

local function frames_to_tc(frames, fps_val, is_df)
    local fps_int = math.max(1, round_int(fps_val or 24))
    local f = math.max(0, math.floor(tonumber(frames) or 0))
    local sep = ":"
    if is_df and (fps_int == 30 or fps_int == 60) then
        local drop = (fps_int == 30) and 2 or 4
        local frames_per_10m = fps_int * 600 - drop * 9
        local frames_per_m = fps_int * 60 - drop
        local d = math.floor(f / frames_per_10m)
        local m = f % frames_per_10m
        if m >= drop then
            f = f + drop * 9 * d + drop * math.floor((m - drop) / frames_per_m)
        else
            f = f + drop * 9 * d
        end
        sep = ";"
    end
    local ff = f % fps_int
    local total_s = math.floor(f / fps_int)
    local ss = total_s % 60
    local mm = math.floor(total_s / 60) % 60
    local hh = math.floor(total_s / 3600)
    return string.format("%02d:%02d:%02d%s%02d", hh, mm, ss, sep, ff)
end

local function estimate_wrapped_lines(text, font_px, avail_px)
    if not text or text == "" then return 1 end
    local safe_w = math.max(200, avail_px)
    local cjk_w = font_px * 1.08
    local asc_w = font_px * 0.60
    local norm = tostring(text):gsub("\r\n", "\n"):gsub("\r", "\n")

    local total_lines = 0
    local start_idx = 1
    while true do
        local nl_pos = norm:find("\n", start_idx, true)
        local seg = nl_pos and norm:sub(start_idx, nl_pos - 1) or norm:sub(start_idx)

        local px = 0
        for i = 1, #seg do
            local b = seg:byte(i)
            if b < 128 then
                px = px + asc_w
            elseif b >= 192 then
                px = px + cjk_w
            end
        end
        local seg_lines = math.max(1, math.ceil(px / safe_w))
        total_lines = total_lines + seg_lines

        if not nl_pos then break end
        start_idx = nl_pos + 1
    end
    return math.max(1, math.min(6, total_lines))
end

local function calc_preview_box_height(text, list_fs, win_w)
    local preview_fs = list_fs + 5
    local avail_px = math.max(220, (win_w or 940) - 62)
    local lines = estimate_wrapped_lines(text, preview_fs, avail_px)
    local line_h = math.ceil(preview_fs * 1.40)
    return lines * line_h + 14, lines
end

-- ─────────────── 样式表 ───────────────

local BTN_STYLE =
    "QPushButton {" ..
    "  background-color: #252529;" ..
    "  color: #dcdcdc;" ..
    "  border: 1px solid #52525a;" ..
    "  border-radius: 5px;" ..
    "  padding: 3px 8px;" ..
    "}" ..
    "QPushButton:hover {" ..
    "  background-color: #36363e;" ..
    "  border: 1px solid #8ab4f8;" ..
    "  color: #ffffff;" ..
    "}" ..
    "QPushButton:pressed {" ..
    "  background-color: #1c1c20;" ..
    "}"

local BTN_FILL_STYLE =
    "QPushButton {" ..
    "  background-color: #253d28;" ..
    "  color: #9be09f;" ..
    "  font-weight: bold;" ..
    "  border: 1px solid #4e8a54;" ..
    "  border-radius: 5px;" ..
    "  padding: 2px 10px;" ..
    "}" ..
    "QPushButton:hover {" ..
    "  background-color: #345c39;" ..
    "  border: 1px solid #86e38f;" ..
    "  color: #ffffff;" ..
    "}" ..
    "QPushButton:pressed {" ..
    "  background-color: #1d3020;" ..
    "}"

local CB_BACKUP_STYLE =
    "QCheckBox {" ..
    "  background-color: #252528;" ..
    "  color: #dcdcdc;" ..
    "  border: 1px solid #55555c;" ..
    "  border-radius: 5px;" ..
    "  padding: 2px 8px;" ..
    "  spacing: 5px;" ..
    "}" ..
    "QCheckBox:hover {" ..
    "  background-color: #38383f;" ..
    "  border: 1px solid #8ab4f8;" ..
    "  color: #ffffff;" ..
    "}"

local BTN_HK_STYLE =
    "QPushButton {" ..
    "  background-color: #2b2618;" ..
    "  color: #ffd57e;" ..
    "  font-weight: bold;" ..
    "  border: 1px solid #8a6d2f;" ..
    "  border-radius: 5px;" ..
    "  padding: 3px 9px;" ..
    "}" ..
    "QPushButton:hover {" ..
    "  background-color: #3d3520;" ..
    "  border: 1px solid #ffca58;" ..
    "  color: #ffffff;" ..
    "}"

local BTN_ACCENT_STYLE =
    "QPushButton {" ..
    "  background-color: #1f3d4d;" ..
    "  color: #9be7ff;" ..
    "  font-weight: bold;" ..
    "  border: 1px solid #3f7a99;" ..
    "  border-radius: 5px;" ..
    "  padding: 3px 9px;" ..
    "}" ..
    "QPushButton:hover {" ..
    "  background-color: #295268;" ..
    "  border: 1px solid #7cd4ff;" ..
    "  color: #ffffff;" ..
    "}"

local SEARCH_STYLE =
    "QLineEdit {" ..
    "  background-color: #1c1c20;" ..
    "  color: #e8e8e8;" ..
    "  border: 1px solid #484850;" ..
    "  border-radius: 5px;" ..
    "  padding: 3px 8px;" ..
    "}" ..
    "QLineEdit:focus {" ..
    "  border: 1px solid #4ec9b0;" ..
    "}"

local PREVIEW_LABEL_STYLE =
    "QLabel {" ..
    "  background-color: #182028;" ..
    "  color: #ffffff;" ..
    "  border: 1px solid #355068;" ..
    "  border-radius: 5px;" ..
    "  padding: 6px 11px;" ..
    "}"

-- ─────────────── UI 窗口构建 ───────────────

local init_fs = cfg.list_font_size
local init_win_w = 960
local init_h = calc_preview_box_height("", init_fs, init_win_w)

local win = disp:AddWindow({
    ID = "SubViewer",
    WindowTitle = "字幕实时看板 V4.2 · DaVinci Resolve",
    Geometry = { 130, 85, init_win_w, 700 },
    MinimumSize = { 700, 350 },
    Events = { Close = true, Resize = true },
}, {
    ui:HGroup({ Spacing = 0, Margin = 0 }, {
        ui:VGroup({ Spacing = 5, Margin = 0, Weight = 1 }, {

            -- 第 1 行工具栏：时间线标题（Weight=1 防遮挡） + 搜索框 + 计数 + 上/下一条 + 字号 + 快捷键 + 刷新
            ui:HGroup({ Weight = 0, Spacing = 5, Margin = 0 }, {
                ui:Label({
                    ID = "lTlInfo",
                    Weight = 1,
                    Text = "正在连接时间线…",
                    MinimumSize = { 140, 28 },
                    Font = ui:Font({ Family = "Microsoft YaHei UI", PixelSize = 12, Bold = true }),
                    StyleSheet = "color:#4ec9b0;",
                }),
                ui:LineEdit({
                    ID = "edSearch",
                    Weight = 0,
                    PlaceholderText = "🔍 搜索字幕词…",
                    MinimumSize = { 155, 28 },
                    MaximumSize = { 215, 28 },
                    Font = ui:Font({ Family = "Microsoft YaHei UI", PixelSize = 12 }),
                    StyleSheet = SEARCH_STYLE,
                    Events = { ReturnPressed = true, TextChanged = true },
                }),
                ui:Label({
                    ID = "lSearchCount",
                    Weight = 0,
                    Text = "",
                    MinimumSize = { 48, 28 },
                    Alignment = { AlignCenter = true },
                    Font = ui:Font({ Family = "Segoe UI", PixelSize = 11, Bold = true }),
                    StyleSheet = "color:#4ec9b0; padding:0 2px;",
                }),
                ui:Button({
                    ID = "bFindPrev",
                    Weight = 0,
                    Text = "◀ 上一条",
                    MinimumSize = { 66, 28 },
                    StyleSheet = BTN_STYLE,
                }),
                ui:Button({
                    ID = "bFindNext",
                    Weight = 0,
                    Text = "下一条 ▶",
                    MinimumSize = { 66, 28 },
                    StyleSheet = BTN_STYLE,
                }),
                ui:Button({
                    ID = "bFontDec",
                    Weight = 0,
                    Text = "A-",
                    ToolTip = "减小字号",
                    MinimumSize = { 32, 28 },
                    StyleSheet = BTN_STYLE,
                }),
                ui:Label({
                    ID = "lFontSize",
                    Weight = 0,
                    Text = tostring(init_fs) .. "px",
                    Font = ui:Font({ Family = "Consolas", PixelSize = 11 }),
                    StyleSheet = "color:#999; padding:0 1px;",
                }),
                ui:Button({
                    ID = "bFontInc",
                    Weight = 0,
                    Text = "A+",
                    ToolTip = "放大字号（上方看板固定比列表大 5px）",
                    MinimumSize = { 32, 28 },
                    StyleSheet = BTN_STYLE,
                }),
                ui:Button({
                    ID = "bHotkeys",
                    Weight = 0,
                    Text = "⚙ 快捷键",
                    ToolTip = "打开字幕快捷键设置与校准面板（ResolveSubHotkeys.exe）",
                    MinimumSize = { 74, 28 },
                    StyleSheet = BTN_HK_STYLE,
                }),
                ui:Button({
                    ID = "bReload",
                    Weight = 0,
                    Text = "↺ 刷新",
                    MinimumSize = { 60, 28 },
                    StyleSheet = BTN_ACCENT_STYLE,
                }),
            }),

            -- 第 2 行信息与工具栏：当前句序号/时码 + 同步状态 + 备份复选框 + 补齐空隙
            ui:HGroup({ Weight = 0, Spacing = 8, Margin = 0 }, {
                ui:Label({
                    ID = "lCurIdx",
                    Weight = 0,
                    Text = "当前字幕：—",
                    Font = ui:Font({ Family = "Segoe UI", PixelSize = 12, Bold = true }),
                    StyleSheet = "color:#ffd57e;",
                }),
                ui:Label({
                    ID = "lCurTc",
                    Weight = 1,
                    Text = "",
                    Font = ui:Font({ Family = "Consolas", PixelSize = 11 }),
                    StyleSheet = "color:#8aa1b4;",
                }),
                ui:Label({
                    ID = "lSyncState",
                    Weight = 0,
                    Text = "● 实时同步中",
                    Font = ui:Font({ Family = "Microsoft YaHei UI", PixelSize = 10 }),
                    StyleSheet = "color:#66bb6a;",
                }),
                ui:CheckBox({
                    ID = "cbBackup",
                    Weight = 0,
                    Text = "备份旧时间线",
                    Checked = cfg.backup_old_timeline,
                    ToolTip = "勾选后在执行「补齐空隙」时将原时间线保留为「原名_Backup」；取消则直接替换",
                    Font = ui:Font({ Family = "Microsoft YaHei UI", PixelSize = 10 }),
                    StyleSheet = CB_BACKUP_STYLE,
                    MinimumSize = { 104, 26 },
                }),
                ui:Button({
                    ID = "bFillGaps",
                    Weight = 0,
                    Text = "补齐空隙",
                    ToolTip = "一键将前一条字幕的结束时间延长至下一条字幕的开始时间，自动消除字幕间隙",
                    MinimumSize = { 78, 26 },
                    StyleSheet = BTN_FILL_STYLE,
                }),
            }),

            -- 当前字幕紧凑自适应高度看板（字号 = 列表字号 + 5px）
            ui:Label({
                ID = "bigPreview",
                Weight = 0,
                Text = "",
                WordWrap = true,
                Alignment = { AlignLeft = true, AlignVCenter = true },
                MinimumSize = { 0, init_h },
                MaximumSize = { 16777215, init_h },
                Font = ui:Font({ Family = "Microsoft YaHei", PixelSize = init_fs + 5, Bold = true }),
                StyleSheet = PREVIEW_LABEL_STYLE,
            }),

            -- 全局大字号字幕列表
            ui:Tree({
                ID = "tree",
                Weight = 1,
                AlternatingRowColors = true,
                RootIsDecorated = false,
                SortingEnabled = false,
                Font = ui:Font({ Family = "Microsoft YaHei", PixelSize = init_fs }),
                Events = { ItemClicked = true },
            }),

            ui:VGap(4, 0),
        }),
        ui:HGap(6, 0),
    }),
})

local itm = win:GetItems()

local hdr = itm.tree:NewItem()
hdr.Text[0] = "#"
hdr.Text[1] = "开始时码"
hdr.Text[2] = "结束时码"
hdr.Text[3] = "字幕内容（点击任意行跳转播放头；支持与快捷键助手同步切条）"
itm.tree:SetHeaderItem(hdr)
itm.tree.ColumnCount = 4

local function apply_column_widths(fs)
    local scale = math.max(1.0, fs / 14.0)
    itm.tree.ColumnWidth[0] = math.floor(50 * scale)
    itm.tree.ColumnWidth[1] = math.floor(120 * scale)
    itm.tree.ColumnWidth[2] = math.floor(120 * scale)
end

apply_column_widths(init_fs)

local function refresh_hotkey_tooltips()
    itm.bFindNext.ToolTip = string.format("下一处搜索结果 / 下一条字幕（快捷键：%s）", hk_display_next)
    itm.bFindPrev.ToolTip = string.format("上一处搜索结果 / 上一条字幕（快捷键：%s）", hk_display_prev)
    itm.edSearch.PlaceholderText = string.format("🔍 搜索字幕（%s 下一条）…", hk_display_next)
end

refresh_hotkey_tooltips()

-- ─────────────── 运行状态与搜索匹配管理 ───────────────

local subs = {}        -- { { uid=str, sf=int, ef=int, text=str }, ... }
local tree_rows = {}
local cur_idx = 0
local fps = 24.0
local last_tl_key = nil
local last_snap_sig = nil
local last_playhead_f = nil
local last_preview_h = init_h
local last_win_w = init_win_w
local is_committing = false

local search_matches = {}  -- 匹配到的字幕行号数组 { 3, 12, 28, ... }
local search_pos = 0       -- 当前处于 search_matches 的第几个 (1..#search_matches)

local function get_current_win_width()
    local ok, g = pcall(function() return win.Geometry end)
    if ok and type(g) == "table" and g[3] and tonumber(g[3]) > 200 then
        last_win_w = tonumber(g[3])
    end
    return last_win_w
end

local function update_preview_card_text(txt)
    local display_txt = txt or ""
    if display_txt:find("<", 1, true) and display_txt:find(">", 1, true) then
        display_txt = display_txt:gsub("<", "＜"):gsub(">", "＞")
    end
    itm.bigPreview.Text = display_txt

    local new_h = calc_preview_box_height(txt or "", cfg.list_font_size, get_current_win_width())
    if new_h ~= last_preview_h then
        last_preview_h = new_h
        itm.bigPreview.MinimumSize = { 0, new_h }
        itm.bigPreview.MaximumSize = { 16777215, new_h }
        pcall(function() win:RecalcLayout() end)
    end
end

local function update_search_count_label()
    local kw = tostring(itm.edSearch.Text or ""):lower():match("^%s*(.-)%s*$")
    if not kw or kw == "" then
        search_matches = {}
        search_pos = 0
        itm.lSearchCount.Text = ""
        return
    end

    local matches = {}
    local found_pos = 0
    for i = 1, #subs do
        if tostring(subs[i].text or ""):lower():find(kw, 1, true) then
            table.insert(matches, i)
            if i == cur_idx then
                found_pos = #matches
            end
        end
    end

    search_matches = matches
    if #matches == 0 then
        search_pos = 0
        itm.lSearchCount.StyleSheet = "color:#e07a68; padding:0 2px;"
        itm.lSearchCount.Text = "0 处"
    else
        itm.lSearchCount.StyleSheet = "color:#4ec9b0; padding:0 2px;"
        if found_pos > 0 then
            search_pos = found_pos
            itm.lSearchCount.Text = string.format("%d / %d", search_pos, #matches)
        elseif search_pos >= 1 and search_pos <= #matches then
            itm.lSearchCount.Text = string.format("%d / %d", search_pos, #matches)
        else
            search_pos = 0
            itm.lSearchCount.Text = string.format("共 %d 处", #matches)
        end
    end
end

-- ─────────────── 读取快照与列表同步 ───────────────

local function obj_unique_id(obj)
    if not obj then return "" end
    local uid = ""
    pcall(function()
        local u = obj:GetUniqueId()
        if u then uid = tostring(u) end
    end)
    if uid ~= "" then return uid end
    pcall(function()
        local m = obj:GetMediaId()
        if m then uid = tostring(m) end
    end)
    return uid
end

local function read_resolve_snapshot()
    local pm = res:GetProjectManager()
    local proj = pm and pm:GetCurrentProject()
    if not proj then return nil end
    local tl = proj:GetCurrentTimeline()
    if not tl then return nil end

    local tl_name = tl:GetName() or "未命名时间线"
    local tl_uid = obj_unique_id(tl)
    if tl_uid == "" then tl_uid = tl_name end

    local fps_val = 24.0
    pcall(function()
        local fn = tonumber(proj:GetSetting("timelineFrameRate"))
        if fn and fn > 0 then fps_val = fn end
    end)

    local items = nil
    local active_track = nil
    local track_count = 0
    pcall(function() track_count = tonumber(tl:GetTrackCount("subtitle")) or 0 end)

    for i = track_count, 1, -1 do
        local enabled = false
        pcall(function() enabled = tl:GetIsTrackEnabled("subtitle", i) end)
        if enabled then
            local lst = tl:GetItemListInTrack("subtitle", i)
            if lst and #lst > 0 then
                items = lst
                active_track = i
                break
            end
        end
    end

    local snap = {}
    local sig_parts = {}
    if items then
        for _, it in ipairs(items) do
            local sf = math.floor(tonumber(it:GetStart()) or 0)
            local ef = math.floor(tonumber(it:GetEnd()) or 0)
            local txt = it:GetName() or ""
            local uid = obj_unique_id(it)
            table.insert(snap, { uid = uid, sf = sf, ef = ef, text = txt })
        end
        table.sort(snap, function(a, b)
            if a.sf ~= b.sf then return a.sf < b.sf end
            return a.ef < b.ef
        end)
        for _, s in ipairs(snap) do
            table.insert(sig_parts, s.sf .. ":" .. s.ef .. ":" .. s.text)
        end
    end

    return {
        tl_key = tl_uid .. "|" .. tl_name,
        tl_name = tl_name,
        track = active_track,
        fps = fps_val,
        snap = snap,
        sig = table.concat(sig_parts, "\31"),
        tl = tl,
        proj = proj,
    }
end

local function find_sub_at_frame(frame)
    if not frame or #subs == 0 then return 0, false end
    for i = 1, #subs do
        local s = subs[i]
        if frame >= s.sf and frame < s.ef then
            return i, true
        end
    end
    local prev_i = 0
    for i = 1, #subs do
        if subs[i].sf <= frame then
            prev_i = i
        else
            break
        end
    end
    return prev_i, false
end

local function update_selection_and_preview(target_i, in_range)
    cur_idx = target_i

    if #subs == 0 then
        itm.lCurIdx.Text = "当前暂无字幕"
        itm.lCurTc.Text = ""
        update_preview_card_text("")
        return
    end

    if cur_idx >= 1 and cur_idx <= #subs then
        local s = subs[cur_idx]
        local dur_s = math.max(0.0, (s.ef - s.sf) / (fps > 0 and fps or 24.0))
        local tag = in_range and "" or "  [播放头位于空隙]"
        itm.lCurIdx.Text = string.format("#%d / %d%s", cur_idx, #subs, tag)
        itm.lCurTc.Text = string.format("%s  →  %s  (%.2fs)",
            to_display(s.sf, fps), to_display(s.ef, fps), dur_s)
        update_preview_card_text(s.text)
    else
        itm.lCurIdx.Text = string.format("播放头位于首条字幕之前（共 %d 条）", #subs)
        itm.lCurTc.Text = ""
        update_preview_card_text("")
    end

    local sel_row = nil
    for i = 1, #tree_rows do
        local r = tree_rows[i]
        local want = (i == cur_idx)
        if r.Selected ~= want then
            r.Selected = want
        end
        if want then sel_row = r end
    end
    if sel_row then
        pcall(function() itm.tree:ScrollToItem(sel_row) end)
    end

    update_search_count_label()
end

local function apply_snapshot(data, force_rebuild)
    local old_len = #subs
    local new_snap = data.snap
    local new_len = #new_snap
    local fps_changed = (data.fps ~= fps)
    fps = data.fps

    if data.track then
        itm.lTlInfo.Text = string.format("🎬 %s · 字幕轨 ST%d（共 %d 条）", data.tl_name, data.track, new_len)
    else
        itm.lTlInfo.Text = string.format("🎬 %s · 暂无已启用的字幕轨", data.tl_name)
    end

    if (not force_rebuild) and (data.tl_key == last_tl_key) and (old_len == new_len) and (#tree_rows == new_len) then
        for i = 1, new_len do
            local ns = new_snap[i]
            local os_item = subs[i]
            local row = tree_rows[i]
            if fps_changed or os_item.sf ~= ns.sf then
                row.Text[1] = to_display(ns.sf, fps)
            end
            if fps_changed or os_item.ef ~= ns.ef then
                row.Text[2] = to_display(ns.ef, fps)
            end
            if os_item.text ~= ns.text then
                row.Text[3] = ns.text
            end
            subs[i] = ns
        end
    else
        subs = new_snap
        tree_rows = {}
        itm.tree:Clear()
        for i = 1, new_len do
            local s = subs[i]
            local row = itm.tree:NewItem()
            row.Text[0] = tostring(i)
            row.Text[1] = to_display(s.sf, fps)
            row.Text[2] = to_display(s.ef, fps)
            row.Text[3] = s.text
            itm.tree:AddTopLevelItem(row)
            tree_rows[i] = row
        end
    end

    last_tl_key = data.tl_key
    last_snap_sig = data.sig
    update_search_count_label()
end

local function poll_resolve(force)
    if is_committing then return end
    local data = read_resolve_snapshot()
    if not data then
        itm.lTlInfo.Text = "⚠ 当前未打开时间线"
        itm.lSyncState.Text = "○ 等待时间线"
        return
    end

    local tl_switched = (data.tl_key ~= last_tl_key)
    local snap_changed = force or tl_switched or (data.sig ~= last_snap_sig)
    if snap_changed then
        apply_snapshot(data, force)
    end

    local cur_f = nil
    pcall(function()
        cur_f = tc_to_frames(data.tl:GetCurrentTimecode(), fps)
    end)

    local ph_moved = (cur_f ~= last_playhead_f)
    if force or tl_switched or ph_moved then
        last_playhead_f = cur_f
        local hit_i, in_range = find_sub_at_frame(cur_f)
        update_selection_and_preview(hit_i, in_range)
    elseif snap_changed then
        -- 字幕内容或时码更新但播放头未动：保持当前高亮行并刷新上方大字卡片
        if cur_idx >= 1 and cur_idx <= #subs then
            update_selection_and_preview(cur_idx, true)
        else
            local hit_i, in_range = find_sub_at_frame(cur_f)
            update_selection_and_preview(hit_i, in_range)
        end
    end
end

-- ─────────────── 导航跳转（字幕列表上/下一条 & 搜索上/下一处）───────────────

local function jump_playhead_to_sub(sub_i)
    if sub_i < 1 or sub_i > #subs then return end
    local data = read_resolve_snapshot()
    if not data or not data.tl then return end
    local target_sf = subs[sub_i].sf
    pcall(function()
        local cur_tc = data.tl:GetCurrentTimecode() or ""
        local is_df = (cur_tc:find(";", 1, true) ~= nil)
        data.tl:SetCurrentTimecode(frames_to_tc(target_sf, fps, is_df))
        last_playhead_f = target_sf
    end)
    update_selection_and_preview(sub_i, true)
end

local function step_sub_row(dir)
    if #subs == 0 then return end
    local base = cur_idx
    if base < 1 or base > #subs then
        base = (dir > 0) and 0 or (#subs + 1)
    end
    local target = math.max(1, math.min(#subs, base + dir))
    jump_playhead_to_sub(target)
end

local function step_search_match(dir)
    update_search_count_label()
    local kw = tostring(itm.edSearch.Text or ""):lower():match("^%s*(.-)%s*$")
    if not kw or kw == "" then
        -- 搜索框为空时，上下按钮直接作为上下条字幕切换
        step_sub_row(dir)
        return
    end
    local total = #search_matches
    if total == 0 then return end

    if search_pos < 1 or search_pos > total then
        -- 从当前选中字幕附近找最近的下一个/上一个匹配项
        if dir > 0 then
            search_pos = 1
            for i = 1, total do
                if search_matches[i] > cur_idx then
                    search_pos = i
                    break
                end
            end
        else
            search_pos = total
            for i = total, 1, -1 do
                if search_matches[i] < cur_idx then
                    search_pos = i
                    break
                end
            end
        end
    else
        search_pos = ((search_pos - 1 + dir) % total) + 1
    end

    local target_sub_i = search_matches[search_pos]
    jump_playhead_to_sub(target_sub_i)
    itm.lSearchCount.Text = string.format("%d / %d", search_pos, total)
end

-- ─────────────── 零 Python 依赖的「补齐空隙」功能 ───────────────

local function find_folder_for_media_item(folder, target_uid)
    if not folder or target_uid == "" then return nil end
    local clips = nil
    pcall(function() clips = folder:GetClipList() end)
    if clips then
        for _, clip in ipairs(clips) do
            if obj_unique_id(clip) == target_uid then
                return folder
            end
        end
    end
    local subs_f = nil
    pcall(function() subs_f = folder:GetSubFolderList() end)
    if subs_f then
        for _, sf in ipairs(subs_f) do
            local found = find_folder_for_media_item(sf, target_uid)
            if found then return found end
        end
    end
    return nil
end

local function get_timeline_media_folder(tl, mp)
    if not tl or not mp then return nil end
    local tl_item = nil
    pcall(function() tl_item = tl:GetMediaPoolItem() end)
    if not tl_item then return nil end
    local t_uid = obj_unique_id(tl_item)
    if t_uid == "" then return nil end
    local root = nil
    pcall(function() root = mp:GetRootFolder() end)
    return find_folder_for_media_item(root, t_uid)
end

local function make_unique_tl_name(proj, base)
    local used = {}
    pcall(function()
        local cnt = tonumber(proj:GetTimelineCount()) or 0
        for i = 1, cnt do
            local t = proj:GetTimelineByIndex(i)
            if t then
                local nm = t:GetName()
                if nm then used[nm] = true end
            end
        end
    end)
    if not used[base] then return base end
    local n = 2
    while used[base .. "_" .. tostring(n)] do
        n = n + 1
    end
    return base .. "_" .. tostring(n)
end

local function fill_gaps()
    if is_committing then return end
    poll_resolve(false)
    if #subs < 2 then
        itm.lSyncState.Text = "ℹ 字幕不足两条"
        return
    end

    local patches = {}
    for i = 1, #subs - 1 do
        local s = subs[i]
        local nxt = subs[i + 1]
        if nxt.sf > s.ef then
            table.insert(patches, {
                num = i,
                uid = s.uid or "",
                sf = s.sf,
                old_dur = math.max(1, s.ef - s.sf),
                new_dur = math.max(1, nxt.sf - s.sf),
            })
        end
    end

    if #patches == 0 then
        itm.lSyncState.Text = "✓ 当前没有空隙"
        return
    end

    local exe_p = find_hotkey_exe()
    if not exe_p then
        itm.lSyncState.Text = "❌ 缺少同目录 ResolveSubHotkeys.exe"
        return
    end

    local data = read_resolve_snapshot()
    if not data or not data.tl or not data.proj then
        itm.lSyncState.Text = "❌ 未找到活动时间线"
        return
    end

    is_committing = true
    itm.lSyncState.Text = string.format("⏳ 正在补齐 %d 处空隙…", #patches)

    local tl = data.tl
    local proj = data.proj
    local saved_tc = nil
    local saved_idx = cur_idx
    pcall(function() saved_tc = tl:GetCurrentTimecode() end)

    local tag = tostring(os.time()) .. "_" .. tostring(math.random(1000, 9999))
    local drt_in = TEMP_DIR .. SEP .. "subviewer_gap_" .. tag .. "_in.drt"
    local drt_out = TEMP_DIR .. SEP .. "subviewer_gap_" .. tag .. "_out.drt"
    local spec_p = TEMP_DIR .. SEP .. "subviewer_gap_" .. tag .. "_spec.txt"
    local stat_p = TEMP_DIR .. SEP .. "subviewer_gap_" .. tag .. "_stat.txt"

    local function cleanup_temp()
        pcall(function() os.remove(drt_in) end)
        pcall(function() os.remove(drt_out) end)
        pcall(function() os.remove(spec_p) end)
        pcall(function() os.remove(stat_p) end)
    end

    local ok_flow, err_msg = pcall(function()
        local exp_ok = tl:Export(drt_in, res.EXPORT_DRT)
        if not exp_ok or not file_exists(drt_in) then
            error("导出 DRT 失败")
        end

        local sf_file = io.open(spec_p, "wb")
        if not sf_file then error("无法写入临时参数文件") end
        for _, s in ipairs(subs) do
            sf_file:write(string.format("ANCHOR\t%s\t%d\t%d\n", s.uid or "", s.sf, math.max(1, s.ef - s.sf)))
        end
        for _, p in ipairs(patches) do
            sf_file:write(string.format("PATCH\t%d\t%s\t%d\t%d\t%d\n", p.num, p.uid, p.sf, p.old_dur, p.new_dur))
        end
        sf_file:close()

        local args = string.format('--fill-gaps "%s" "%s" "%s" "%s"', drt_in, drt_out, spec_p, stat_p)
        launch_exe_no_console(exe_p, args, 0)

        -- 等待后台 C# 引擎生成结果（通常 < 100ms）
        local waited = 0
        while not file_exists(stat_p) and waited < 8000 do
            sleep_ms(40)
            waited = waited + 40
        end
        if not file_exists(stat_p) then
            error("补齐空隙处理超时")
        end

        local rf = io.open(stat_p, "r")
        local stat_txt = rf and rf:read("*a") or ""
        if rf then rf:close() end
        if not stat_txt:match("^OK|") then
            error(stat_txt:gsub("^ERR|", ""))
        end

        local mp = proj:GetMediaPool()
        local old_name = tl:GetName() or "Timeline"
        local tmp_name = old_name .. "__gap_" .. tag

        local browse_folder = nil
        pcall(function() browse_folder = mp:GetCurrentFolder() end)
        local tl_folder = get_timeline_media_folder(tl, mp)
        if tl_folder then
            pcall(function() mp:SetCurrentFolder(tl_folder) end)
        end

        local new_tl = mp:ImportTimelineFromFile(drt_out, { timelineName = tmp_name })
        if browse_folder then
            pcall(function() mp:SetCurrentFolder(browse_folder) end)
        end

        if not new_tl then
            error("导入新时间线失败")
        end

        local want_backup = itm.cbBackup.Checked
        if want_backup then
            local bk_name = make_unique_tl_name(proj, old_name .. "_Backup")
            if tl:SetName(bk_name) then
                new_tl:SetName(old_name)
            end
        else
            proj:SetCurrentTimeline(new_tl)
            if mp:DeleteTimelines({ tl }) then
                new_tl:SetName(old_name)
            end
        end

        proj:SetCurrentTimeline(new_tl)
        if saved_tc then
            pcall(function() new_tl:SetCurrentTimecode(saved_tc) end)
        end
    end)

    cleanup_temp()
    is_committing = false

    if ok_flow then
        poll_resolve(true)
        if saved_idx >= 1 and saved_idx <= #subs then
            update_selection_and_preview(saved_idx, true)
        end
        itm.lSyncState.Text = string.format("✅ 已补齐 %d 处空隙", #patches)
    else
        itm.lSyncState.Text = "❌ " .. tostring(err_msg or "补齐失败")
    end
end

-- ─────────────── 快捷键助手 IPC 实时消息监听 ───────────────

local last_ipc_seq = ""
local last_ipc_time = 0

local function read_ipc_seq_and_cmd()
    local f = io.open(IPC_FILE_PATH, "r")
    if not f then return nil, nil end
    local line = f:read("*l")
    f:close()
    if not line or line == "" then return nil, nil end
    local seq, cmd = line:match("^([^|]+)|(.+)$")
    return seq, cmd
end

do
    local init_seq = read_ipc_seq_and_cmd()
    if init_seq then last_ipc_seq = init_seq end
end

local function process_ipc_command()
    local seq, cmd = read_ipc_seq_and_cmd()
    if not seq or seq == last_ipc_seq then return end
    last_ipc_seq = seq
    last_ipc_time = os.clock()

    if cmd == "search_next" then
        step_search_match(1)
    elseif cmd == "search_prev" then
        step_search_match(-1)
    elseif cmd == "sub_next" then
        step_sub_row(1)
    elseif cmd == "sub_prev" then
        step_sub_row(-1)
    elseif cmd == "resolve_nav_next" or cmd == "resolve_nav_prev" then
        local dir = (cmd == "resolve_nav_next") and 1 or -1
        local prev_i = cur_idx
        local prev_ph = last_playhead_f
        poll_resolve(false)
        -- 若达芬奇检查器切换上下条时未驱动播放头移动，看板主动同步跟进上下行！
        if last_playhead_f == prev_ph and cur_idx == prev_i and #subs > 0 then
            local next_i = math.max(1, math.min(#subs, (cur_idx > 0 and cur_idx or 1) + dir))
            update_selection_and_preview(next_i, true)
        end
    elseif cmd == "reload_hotkeys" then
        read_hotkey_ini_labels()
        refresh_hotkey_tooltips()
    end
end

-- ─────────────── UI 控件事件绑定 ───────────────

function win.On.tree.ItemClicked(ev)
    if not ev or not ev.item then return end
    local n = tonumber(tostring(ev.item.Text[0] or ""))
    if n and n >= 1 and n <= #subs then
        jump_playhead_to_sub(n)
    end
end

local function change_font_size(delta)
    local new_fs = math.max(11, math.min(26, cfg.list_font_size + delta))
    if new_fs == cfg.list_font_size then return end
    cfg.list_font_size = new_fs
    save_config()

    itm.lFontSize.Text = tostring(new_fs) .. "px"
    itm.tree.Font = ui:Font({ Family = "Microsoft YaHei", PixelSize = new_fs })
    itm.bigPreview.Font = ui:Font({ Family = "Microsoft YaHei", PixelSize = new_fs + 5, Bold = true })
    apply_column_widths(new_fs)
    last_preview_h = -1
    poll_resolve(true)
end

function win.On.bFontDec.Clicked(ev) change_font_size(-1) end
function win.On.bFontInc.Clicked(ev) change_font_size(1) end
function win.On.bReload.Clicked(ev)
    itm.lSyncState.Text = "● 实时同步中"
    poll_resolve(true)
end
function win.On.bFindPrev.Clicked(ev) step_search_match(-1) end
function win.On.bFindNext.Clicked(ev) step_search_match(1) end
function win.On.edSearch.TextChanged(ev)
    search_pos = 0
    update_search_count_label()
end
function win.On.edSearch.ReturnPressed(ev)
    -- 若刚刚已由 ResolveSubHotkeys.exe 的全局钩子处理过，则跳过避免重复跳两次
    if (os.clock() - last_ipc_time) < 0.22 then return end
    local shift = false
    pcall(function()
        local mods = fu_app:GetModifiers()
        if mods and mods.ShiftModifier then shift = true end
    end)
    step_search_match(shift and -1 or 1)
end

function win.On.cbBackup.Clicked(ev)
    cfg.backup_old_timeline = itm.cbBackup.Checked
    save_config()
end

function win.On.bFillGaps.Clicked(ev)
    fill_gaps()
end

function win.On.bHotkeys.Clicked(ev)
    HOTKEY_EXE_PATH = find_hotkey_exe()
    if HOTKEY_EXE_PATH then
        launch_exe_no_console(HOTKEY_EXE_PATH, "--show-panel", 1)
    else
        itm.lSyncState.Text = "⚠ 未找到同目录 ResolveSubHotkeys.exe"
    end
end

function win.On.SubViewer.Resize(ev)
    if cur_idx >= 1 and cur_idx <= #subs then
        update_preview_card_text(subs[cur_idx].text)
    else
        update_preview_card_text("")
    end
end

-- 80ms 高频轮询 IPC 快捷键消息，每 3 拍 (240ms) 轮询一次达芬奇时间线快照
local sync_timer = nil
local tick_counter = 0
pcall(function()
    sync_timer = ui:Timer({ ID = "LuaSubViewerTimer", Interval = 80, SingleShot = false })
end)

function disp.On.Timeout(ev)
    if ev and ev.who and ev.who ~= "LuaSubViewerTimer" then return end
    pcall(process_ipc_command)
    tick_counter = tick_counter + 1
    if tick_counter >= 3 then
        tick_counter = 0
        pcall(function() poll_resolve(false) end)
    end
end

function win.On.SubViewer.Close(ev)
    if sync_timer then
        pcall(function() sync_timer:Stop() end)
    end
    disp:ExitLoop()
end

win:Show()
pcall(function() win:RecalcLayout() end)
poll_resolve(true)

if sync_timer then
    pcall(function() sync_timer:Start() end)
end

disp:RunLoop()
win:Hide()
