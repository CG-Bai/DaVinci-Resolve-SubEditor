--[[
SubViewer V4.3 — DaVinci Resolve 零依赖实时字幕看板（原生 Lua 版）

特点：
  1. 基于达芬奇内置 Lua 引擎运行，电脑无需安装 Python 或任何第三方环境，下载即用。
  2. 完整支持达芬奇「添加字幕区域 (Add Subtitle Region)」多区域同显与多字幕轨道识别：
     可一键合并同屏预览双语/多区域字幕，也可通过下拉框单独切换任意字幕区域。
  3. 左上角时间线标题自适应撑满防遮挡；上方预览看板固定为「列表字号 + 5px」，随字数与同屏多轨行数自动伸缩。
  4. 搜索栏实时显示匹配数量（如 2 / 5），带「◀ / ▶」上下处跳转按钮，并与 ResolveSubHotkeys.exe 的
     「上一条 / 下一条」快捷键实时同步（无论焦点在搜索框、下方字幕列表还是达芬奇检查器，均同步响应！）。
  5. 内置零 Python 依赖的按区域独立「补齐空隙」功能（互不串轨，支持勾选是否备份旧时间线并自动记忆）。
]]

local APP_VERSION = "V4.3"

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

-- ─────────────── TSV 转义与工具函数 ───────────────

local function escape_tsv(s)
    if not s or s == "" then return "" end
    return (tostring(s)
        :gsub("\\", "\\\\")
        :gsub("\t", "\\t")
        :gsub("\r", "\\r")
        :gsub("\n", "\\n"))
end

local function unescape_tsv(s)
    if not s or s == "" then return "" end
    local out = {}
    local i = 1
    local len = #s
    while i <= len do
        local c = s:sub(i, i)
        if c == "\\" and i < len then
            local n = s:sub(i + 1, i + 1)
            if n == "t" then table.insert(out, "\t")
            elseif n == "r" then table.insert(out, "\r")
            elseif n == "n" then table.insert(out, "\n")
            elseif n == "\\" then table.insert(out, "\\")
            else table.insert(out, "\\" .. n) end
            i = i + 2
        else
            table.insert(out, c)
            i = i + 1
        end
    end
    return table.concat(out)
end

local function split_tsv(line)
    local cols = {}
    local start_p = 1
    while true do
        local tab_p = line:find("\t", start_p, true)
        if not tab_p then
            table.insert(cols, line:sub(start_p))
            break
        end
        table.insert(cols, line:sub(start_p, tab_p - 1))
        start_p = tab_p + 1
    end
    return cols
end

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
    return math.max(1, math.min(8, total_lines))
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

local COMBO_STYLE =
    "QComboBox {" ..
    "  background-color: #22252c;" ..
    "  color: #cfe8ff;" ..
    "  border: 1px solid #4b5d73;" ..
    "  border-radius: 5px;" ..
    "  padding: 2px 8px;" ..
    "}" ..
    "QComboBox:hover {" ..
    "  border: 1px solid #8ab4f8;" ..
    "  color: #ffffff;" ..
    "}" ..
    "QComboBox QAbstractItemView {" ..
    "  background-color: #202228;" ..
    "  color: #e4e4e8;" ..
    "  selection-background-color: #2c5278;" ..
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
    WindowTitle = "字幕实时看板 " .. APP_VERSION .. " · DaVinci Resolve",
    Geometry = { 130, 85, init_win_w, 700 },
    MinimumSize = { 720, 350 },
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
                    ToolTip = "重新扫描全部字幕轨道与添加的字幕区域",
                    MinimumSize = { 60, 28 },
                    StyleSheet = BTN_ACCENT_STYLE,
                }),
            }),

            -- 第 2 行信息与多区域栏：当前句序号/时码 + 字幕区域选择下拉框 + 同步状态 + 备份复选框 + 补齐空隙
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
                ui:ComboBox({
                    ID = "cbRegion",
                    Weight = 0,
                    MinimumSize = { 165, 26 },
                    MaximumSize = { 235, 26 },
                    Font = ui:Font({ Family = "Microsoft YaHei UI", PixelSize = 11 }),
                    ToolTip = "切换查看全部字幕轨道/字幕区域，或单独查看某一字幕区域",
                    StyleSheet = COMBO_STYLE,
                    Events = { CurrentIndexChanged = true },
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
                    ToolTip = "按各字幕区域独立延长前句结束时间至后句开始时间（多区域互不串轨）",
                    MinimumSize = { 78, 26 },
                    StyleSheet = BTN_FILL_STYLE,
                }),
            }),

            -- 当前字幕紧凑自适应高度看板（字号 = 列表字号 + 5px；多区域同显时自动双行/多行展示）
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
hdr.Text[1] = "区域"
hdr.Text[2] = "开始时码"
hdr.Text[3] = "结束时码"
hdr.Text[4] = "字幕内容（点击任意行跳转播放头；支持与快捷键助手同步切条）"
itm.tree:SetHeaderItem(hdr)
itm.tree.ColumnCount = 5

local has_multiple_regions = false

local function apply_column_widths(fs)
    local scale = math.max(1.0, fs / 14.0)
    itm.tree.ColumnWidth[0] = math.floor(50 * scale)
    itm.tree.ColumnWidth[1] = has_multiple_regions and math.floor(82 * scale) or 0
    itm.tree.ColumnWidth[2] = math.floor(120 * scale)
    itm.tree.ColumnWidth[3] = math.floor(120 * scale)
end

apply_column_widths(init_fs)

local function refresh_hotkey_tooltips()
    itm.bFindNext.ToolTip = string.format("下一处搜索结果 / 下一条字幕（快捷键：%s）", hk_display_next)
    itm.bFindPrev.ToolTip = string.format("上一处搜索结果 / 上一条字幕（快捷键：%s）", hk_display_prev)
    itm.edSearch.PlaceholderText = string.format("🔍 搜索字幕（%s 下一条）…", hk_display_next)
end

refresh_hotkey_tooltips()

-- ─────────────── 运行状态、多区域缓存与搜索匹配管理 ───────────────

local subs = {}             -- 当前视图过滤后的有序字幕列表 { { uid, sf, ef, text, track, region, reg_tag }, ... }
local tree_rows = {}
local cur_idx = 0
local fps = 24.0
local last_tl_key = nil
local last_snap_sig = nil
local last_playhead_f = nil
local last_preview_h = init_h
local last_win_w = init_win_w
local is_committing = false

-- 多字幕区域缓存与下拉框状态
local drt_cached_tl_key = nil
local drt_cached_api_sig = nil
local drt_regions = {}       -- { { key="1:1", track=1, region=1, enabled=true, track_name="ST1", region_name="区域 1", items={...} }, ... }
local pending_drt_resync = false
local inspector_focus_text = nil

local combo_options = {}     -- { { id="ALL"|"1:1", label="..." }, ... }
local selected_filter = "ALL"
local last_combo_sig = ""
local updating_combo = false

local search_matches = {}
local search_pos = 0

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

-- ─────────────── 读取达芬奇 API + 多字幕区域 DRT 协同解析 ───────────────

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

local function make_short_reg_tag(track_idx, region_idx, region_name, multi_tracks)
    local r_short = "R" .. tostring(region_idx)
    if region_name and region_name ~= "" and not region_name:match("^区域%s*%d+$") and region_name ~= "Subtitle" then
        r_short = region_name
    end
    if multi_tracks then
        return string.format("ST%d·%s", track_idx, r_short)
    end
    return r_short
end

local function collect_api_tracks(tl)
    local track_count = 0
    pcall(function() track_count = tonumber(tl:GetTrackCount("subtitle")) or 0 end)
    local tracks = {}
    local sig_parts = { tostring(track_count) }

    for t = 1, track_count do
        local enabled = true
        pcall(function() enabled = tl:GetIsTrackEnabled("subtitle", t) end)
        local tname = "ST" .. tostring(t)
        pcall(function()
            local nm = tl:GetTrackName("subtitle", t)
            if nm and nm ~= "" then tname = tostring(nm) end
        end)

        local raw_items = nil
        pcall(function() raw_items = tl:GetItemListInTrack("subtitle", t) end)
        local parsed_items = {}
        if raw_items then
            for _, it in ipairs(raw_items) do
                local sf = math.floor(tonumber(it:GetStart()) or 0)
                local ef = math.floor(tonumber(it:GetEnd()) or 0)
                local txt = it:GetName() or ""
                local uid = obj_unique_id(it):lower()
                table.insert(parsed_items, { uid = uid, sf = sf, ef = ef, text = txt })
            end
            table.sort(parsed_items, function(a, b)
                if a.sf ~= b.sf then return a.sf < b.sf end
                return a.ef < b.ef
            end)
        end

        tracks[t] = {
            track = t,
            enabled = enabled and true or false,
            name = tname,
            items = parsed_items,
        }
        table.insert(sig_parts, string.format("%d:%s:%d", t, enabled and "1" or "0", #parsed_items))
    end

    return tracks, track_count, table.concat(sig_parts, "|")
end

local function fetch_regions_via_drt(tl, tl_uid, tl_name, api_tracks, track_count)
    local exe_p = find_hotkey_exe()
    if not exe_p or not res.EXPORT_DRT then return nil end

    local tag = tostring(os.time()) .. "_" .. tostring(math.random(1000, 9999))
    local drt_p  = TEMP_DIR .. SEP .. "subviewer_reg_" .. tag .. ".drt"
    local spec_p = TEMP_DIR .. SEP .. "subviewer_reg_" .. tag .. "_spec.txt"
    local out_p  = TEMP_DIR .. SEP .. "subviewer_reg_" .. tag .. "_out.txt"
    local stat_p = TEMP_DIR .. SEP .. "subviewer_reg_" .. tag .. "_stat.txt"

    local function cleanup()
        pcall(function() os.remove(drt_p) end)
        pcall(function() os.remove(spec_p) end)
        pcall(function() os.remove(out_p) end)
        pcall(function() os.remove(stat_p) end)
    end

    local parsed_regions = nil
    pcall(function()
        local exp_ok = tl:Export(drt_p, res.EXPORT_DRT)
        if not exp_ok or not file_exists(drt_p) then return end

        local sf = io.open(spec_p, "wb")
        if not sf then return end
        sf:write(string.format("TIMELINE\t%s\t%s\n", tl_uid or "", escape_tsv(tl_name or "")))
        for t = 1, track_count do
            local tr = api_tracks[t]
            if tr then
                sf:write(string.format("TRACK\t%d\t%s\t%s\n", t, tr.enabled and "1" or "0", escape_tsv(tr.name)))
                for _, it in ipairs(tr.items) do
                    sf:write(string.format("API_ITEM\t%d\t%s\t%d\t%d\t%s\n",
                        t, it.uid or "", it.sf, it.ef, escape_tsv(it.text or "")))
                end
            end
        end
        sf:close()

        local args = string.format('--read-drt "%s" "%s" "%s" "%s"', drt_p, spec_p, out_p, stat_p)
        launch_exe_no_console(exe_p, args, 0)

        local waited = 0
        while not file_exists(stat_p) and waited < 5000 do
            sleep_ms(25)
            waited = waited + 25
        end
        if not file_exists(stat_p) or not file_exists(out_p) then return end

        local stf = io.open(stat_p, "r")
        local st_txt = stf and stf:read("*a") or ""
        if stf then stf:close() end
        if not st_txt:match("^OK|") then return end

        local reg_list = {}
        local reg_map = {}
        local of = io.open(out_p, "r")
        if not of then return end
        for line in of:lines() do
            line = line:gsub("\r$", "")
            if line ~= "" then
                local cols = split_tsv(line)
                if cols[1] == "REGION" and #cols >= 7 then
                    local t_idx = tonumber(cols[2]) or 1
                    local r_idx = tonumber(cols[3]) or 1
                    local en = (cols[4] == "1")
                    local t_nm = unescape_tsv(cols[5])
                    local r_nm = unescape_tsv(cols[6])
                    local key = tostring(t_idx) .. ":" .. tostring(r_idx)
                    local reg_obj = {
                        key = key,
                        track = t_idx,
                        region = r_idx,
                        enabled = en,
                        track_name = t_nm,
                        region_name = r_nm,
                        items = {},
                    }
                    table.insert(reg_list, reg_obj)
                    reg_map[key] = reg_obj
                elseif cols[1] == "SUB" and #cols >= 7 then
                    local t_idx = tonumber(cols[2]) or 1
                    local r_idx = tonumber(cols[3]) or 1
                    local key = tostring(t_idx) .. ":" .. tostring(r_idx)
                    local reg_obj = reg_map[key]
                    if reg_obj then
                        table.insert(reg_obj.items, {
                            uid = tostring(cols[4] or ""):lower(),
                            sf = tonumber(cols[5]) or 0,
                            ef = tonumber(cols[6]) or 0,
                            text = unescape_tsv(cols[7]),
                            track = t_idx,
                            region = r_idx,
                        })
                    end
                end
            end
        end
        of:close()
        parsed_regions = reg_list
    end)

    cleanup()
    return parsed_regions
end

local function build_fallback_regions_from_api(api_tracks, track_count)
    local list = {}
    for t = 1, track_count do
        local tr = api_tracks[t]
        if tr and (#tr.items > 0 or track_count == 1) then
            local items_copy = {}
            for _, it in ipairs(tr.items) do
                table.insert(items_copy, {
                    uid = it.uid,
                    sf = it.sf,
                    ef = it.ef,
                    text = it.text,
                    track = t,
                    region = 1,
                })
            end
            table.insert(list, {
                key = tostring(t) .. ":1",
                track = t,
                region = 1,
                enabled = tr.enabled,
                track_name = tr.name,
                region_name = "区域 1",
                items = items_copy,
            })
        end
    end
    return list
end

local function sync_region_combobox(regions, multi_tracks)
    local enabled_regions = 0
    local total_enabled_subs = 0
    for _, r in ipairs(regions) do
        if r.enabled and #r.items > 0 then
            enabled_regions = enabled_regions + 1
            total_enabled_subs = total_enabled_subs + #r.items
        end
    end

    local opts = {}
    if enabled_regions >= 2 or #regions >= 2 then
        table.insert(opts, {
            id = "ALL",
            label = string.format("全部启用区域（%d 条）", total_enabled_subs),
        })
    end

    for _, r in ipairs(regions) do
        local prefix = multi_tracks and string.format("ST%d · %s", r.track, r.region_name) or string.format("ST%d · %s", r.track, r.region_name)
        local dis_tag = r.enabled and "" or " [未启用]"
        table.insert(opts, {
            id = r.key,
            label = string.format("%s（%d 条）%s", prefix, #r.items, dis_tag),
        })
    end

    if #opts == 0 then
        table.insert(opts, { id = "ALL", label = "暂无字幕区域" })
    end

    -- 校验当前 selected_filter 是否仍然有效
    local valid_sel = false
    local sel_index = 0
    for idx, op in ipairs(opts) do
        if op.id == selected_filter then
            valid_sel = true
            sel_index = idx - 1
            break
        end
    end
    if not valid_sel then
        selected_filter = opts[1].id
        sel_index = 0
    end

    local sig_tbl = { selected_filter }
    for _, op in ipairs(opts) do
        table.insert(sig_tbl, op.id .. "=" .. op.label)
    end
    local new_sig = table.concat(sig_tbl, "||")

    combo_options = opts
    if new_sig ~= last_combo_sig then
        last_combo_sig = new_sig
        updating_combo = true
        pcall(function()
            itm.cbRegion:Clear()
            for _, op in ipairs(opts) do
                itm.cbRegion:AddItem(op.label)
            end
            itm.cbRegion.CurrentIndex = sel_index
        end)
        updating_combo = false
    end
end

local function read_resolve_snapshot(force_drt)
    local pm = res:GetProjectManager()
    local proj = pm and pm:GetCurrentProject()
    if not proj then return nil end
    local tl = proj:GetCurrentTimeline()
    if not tl then return nil end

    local tl_name = tl:GetName() or "未命名时间线"
    local tl_uid = obj_unique_id(tl)
    if tl_uid == "" then tl_uid = tl_name end
    local tl_key = tl_uid .. "|" .. tl_name

    local fps_val = 24.0
    pcall(function()
        local fn = tonumber(proj:GetSetting("timelineFrameRate"))
        if fn and fn > 0 then fps_val = fn end
    end)

    local api_tracks, track_count, api_sig = collect_api_tracks(tl)

    local need_drt = force_drt
        or pending_drt_resync
        or (tl_key ~= drt_cached_tl_key)
        or (api_sig ~= drt_cached_api_sig)

    if need_drt then
        pending_drt_resync = false
        local parsed = fetch_regions_via_drt(tl, tl_uid, tl_name, api_tracks, track_count)
        if parsed and #parsed > 0 then
            drt_regions = parsed
        else
            drt_regions = build_fallback_regions_from_api(api_tracks, track_count)
        end
        drt_cached_tl_key = tl_key
        drt_cached_api_sig = api_sig
    end

    -- 将 240ms 实时 API 默认区域 (Region 1) 数据无损合并进缓存，使默认区域修改无需导出 DRT 也 0 延迟更新
    local merged_regions = {}
    local distinct_tracks = {}
    for _, r in ipairs(drt_regions) do
        local tr_api = api_tracks[r.track]
        local en = tr_api and tr_api.enabled or r.enabled
        local items_list = r.items
        if r.region == 1 and tr_api and #tr_api.items == #r.items then
            items_list = {}
            for i = 1, #tr_api.items do
                local ai = tr_api.items[i]
                table.insert(items_list, {
                    uid = (ai.uid ~= "" and ai.uid) or r.items[i].uid,
                    sf = ai.sf,
                    ef = ai.ef,
                    text = ai.text,
                    track = r.track,
                    region = 1,
                })
            end
        end
        distinct_tracks[r.track] = true
        table.insert(merged_regions, {
            key = r.key,
            track = r.track,
            region = r.region,
            enabled = en,
            track_name = r.track_name,
            region_name = r.region_name,
            items = items_list,
        })
    end

    local track_num_cnt = 0
    for _ in pairs(distinct_tracks) do track_num_cnt = track_num_cnt + 1 end
    local multi_tracks = (track_num_cnt > 1)

    sync_region_combobox(merged_regions, multi_tracks)

    local active_reg_cnt = 0
    for _, r in ipairs(merged_regions) do
        if #r.items > 0 then active_reg_cnt = active_reg_cnt + 1 end
    end
    local multi_regs = (active_reg_cnt >= 2)

    local snap = {}
    local sig_parts = { selected_filter, multi_regs and "M1" or "M0" }
    local active_desc_parts = {}

    for _, r in ipairs(merged_regions) do
        local include = false
        if selected_filter == "ALL" then
            include = r.enabled
        else
            include = (r.key == selected_filter)
        end

        if include and #r.items > 0 then
            table.insert(active_desc_parts, string.format("ST%d·%s", r.track, r.region_name))
            local r_tag = make_short_reg_tag(r.track, r.region, r.region_name, multi_tracks)
            for _, it in ipairs(r.items) do
                table.insert(snap, {
                    uid = it.uid,
                    sf = it.sf,
                    ef = it.ef,
                    text = it.text,
                    track = r.track,
                    region = r.region,
                    reg_tag = r_tag,
                })
            end
        end
    end

    -- 若全部轨道均被禁用但在 ALL 模式下为空，回退显示首个非空区域方便查看
    if #snap == 0 and selected_filter == "ALL" then
        for _, r in ipairs(merged_regions) do
            if #r.items > 0 then
                table.insert(active_desc_parts, string.format("ST%d·%s[未启用]", r.track, r.region_name))
                local r_tag = make_short_reg_tag(r.track, r.region, r.region_name, multi_tracks)
                for _, it in ipairs(r.items) do
                    table.insert(snap, {
                        uid = it.uid,
                        sf = it.sf,
                        ef = it.ef,
                        text = it.text,
                        track = r.track,
                        region = r.region,
                        reg_tag = r_tag,
                    })
                end
            end
        end
    end

    table.sort(snap, function(a, b)
        if a.sf ~= b.sf then return a.sf < b.sf end
        if a.track ~= b.track then return a.track < b.track end
        if a.region ~= b.region then return a.region < b.region end
        return a.ef < b.ef
    end)

    for _, s in ipairs(snap) do
        table.insert(sig_parts, string.format("%d:%d:%d:%d:%s", s.track, s.region, s.sf, s.ef, s.text))
    end

    return {
        tl_key = tl_key,
        tl_uid = tl_uid,
        tl_name = tl_name,
        multi_regs = multi_regs,
        reg_count = active_reg_cnt,
        desc = table.concat(active_desc_parts, " + "),
        fps = fps_val,
        snap = snap,
        sig = table.concat(sig_parts, "\31"),
        tl = tl,
        proj = proj,
    }
end

local function find_sub_at_frame(frame)
    if not frame or #subs == 0 then return 0, false end
    local hits = {}
    for i = 1, #subs do
        local s = subs[i]
        if frame >= s.sf and frame < s.ef then
            table.insert(hits, i)
        end
    end
    if #hits > 0 then
        -- 若同一帧有多条同显区域字幕，优先高亮与检查器当前焦点文本一致的那一条
        if inspector_focus_text and inspector_focus_text ~= "" then
            for _, idx in ipairs(hits) do
                if subs[idx].text == inspector_focus_text then
                    return idx, true
                end
            end
        end
        for _, idx in ipairs(hits) do
            if idx == cur_idx then return idx, true end
        end
        return hits[1], true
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

local function build_concurrent_preview_text(primary_idx, ref_frame, in_range)
    if primary_idx < 1 or primary_idx > #subs then return "" end
    local primary = subs[primary_idx]
    if not has_multiple_regions or selected_filter ~= "ALL" or not in_range or not ref_frame then
        return primary.text or ""
    end

    local active_list = {}
    for i = 1, #subs do
        local s = subs[i]
        if ref_frame >= s.sf and ref_frame < s.ef then
            table.insert(active_list, s)
        end
    end
    if #active_list <= 1 then
        return primary.text or ""
    end

    -- 画面上通常是后添加的区域在上方或按区域号排列，按区域倒序展示贴合达芬奇监看器上下双行视觉
    table.sort(active_list, function(a, b)
        if a.track ~= b.track then return a.track > b.track end
        return a.region > b.region
    end)

    local lines = {}
    for _, s in ipairs(active_list) do
        table.insert(lines, string.format("[%s] %s", s.reg_tag or ("R" .. tostring(s.region)), s.text or ""))
    end
    return table.concat(lines, "\n")
end

local function update_selection_and_preview(target_i, in_range, ref_frame)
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
        local reg_badge = has_multiple_regions and (" · " .. tostring(s.reg_tag or "")) or ""
        itm.lCurIdx.Text = string.format("#%d / %d%s%s", cur_idx, #subs, reg_badge, tag)
        itm.lCurTc.Text = string.format("%s  →  %s  (%.2fs)",
            to_display(s.sf, fps), to_display(s.ef, fps), dur_s)

        local frame_for_preview = ref_frame or last_playhead_f or s.sf
        update_preview_card_text(build_concurrent_preview_text(cur_idx, frame_for_preview, in_range))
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
    local reg_col_changed = (data.multi_regs ~= has_multiple_regions)
    fps = data.fps
    has_multiple_regions = data.multi_regs

    if reg_col_changed then
        apply_column_widths(cfg.list_font_size)
    end

    if data.reg_count >= 2 then
        itm.lTlInfo.Text = string.format("🎬 %s · %d 个字幕区域（当前显示 %d 条）", data.tl_name, data.reg_count, new_len)
    elseif data.desc and data.desc ~= "" then
        itm.lTlInfo.Text = string.format("🎬 %s · %s（共 %d 条）", data.tl_name, data.desc, new_len)
    else
        itm.lTlInfo.Text = string.format("🎬 %s · 暂无已启用的字幕", data.tl_name)
    end

    if (not force_rebuild) and (not reg_col_changed) and (data.tl_key == last_tl_key) and (old_len == new_len) and (#tree_rows == new_len) then
        for i = 1, new_len do
            local ns = new_snap[i]
            local os_item = subs[i]
            local row = tree_rows[i]
            if os_item.reg_tag ~= ns.reg_tag then
                row.Text[1] = ns.reg_tag or ""
            end
            if fps_changed or os_item.sf ~= ns.sf then
                row.Text[2] = to_display(ns.sf, fps)
            end
            if fps_changed or os_item.ef ~= ns.ef then
                row.Text[3] = to_display(ns.ef, fps)
            end
            if os_item.text ~= ns.text then
                row.Text[4] = ns.text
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
            row.Text[1] = s.reg_tag or ""
            row.Text[2] = to_display(s.sf, fps)
            row.Text[3] = to_display(s.ef, fps)
            row.Text[4] = s.text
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
    local data = read_resolve_snapshot(force)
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
        update_selection_and_preview(hit_i, in_range, cur_f)
    elseif snap_changed then
        if cur_idx >= 1 and cur_idx <= #subs then
            update_selection_and_preview(cur_idx, true, cur_f)
        else
            local hit_i, in_range = find_sub_at_frame(cur_f)
            update_selection_and_preview(hit_i, in_range, cur_f)
        end
    end
end

-- ─────────────── 导航跳转（字幕列表上/下一条 & 搜索上/下一处）───────────────

local function jump_playhead_to_sub(sub_i)
    if sub_i < 1 or sub_i > #subs then return end
    local pm = res:GetProjectManager()
    local proj = pm and pm:GetCurrentProject()
    local tl = proj and proj:GetCurrentTimeline()
    if not tl then return end
    local target_sf = subs[sub_i].sf
    inspector_focus_text = subs[sub_i].text
    pcall(function()
        local cur_tc = tl:GetCurrentTimecode() or ""
        local is_df = (cur_tc:find(";", 1, true) ~= nil)
        tl:SetCurrentTimecode(frames_to_tc(target_sf, fps, is_df))
        last_playhead_f = target_sf
    end)
    update_selection_and_preview(sub_i, true, target_sf)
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
        step_sub_row(dir)
        return
    end
    local total = #search_matches
    if total == 0 then return end

    if search_pos < 1 or search_pos > total then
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

-- ─────────────── 零 Python 依赖的按区域独立「补齐空隙」功能 ───────────────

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
    poll_resolve(true)
    if #subs < 2 then
        itm.lSyncState.Text = "ℹ 字幕不足两条"
        return
    end

    -- 按 (track, region) 分组各自独立计算空隙，确保多字幕区域同屏显示时绝不跨区域串改
    local by_region = {}
    local region_order = {}
    for _, s in ipairs(subs) do
        local rk = tostring(s.track or 1) .. ":" .. tostring(s.region or 1)
        if not by_region[rk] then
            by_region[rk] = {}
            table.insert(region_order, rk)
        end
        table.insert(by_region[rk], s)
    end

    local patches = {}
    local patch_seq = 0
    for _, rk in ipairs(region_order) do
        local rlist = by_region[rk]
        table.sort(rlist, function(a, b)
            if a.sf ~= b.sf then return a.sf < b.sf end
            return a.ef < b.ef
        end)
        for i = 1, #rlist - 1 do
            local s = rlist[i]
            local nxt = rlist[i + 1]
            if nxt.sf > s.ef then
                patch_seq = patch_seq + 1
                table.insert(patches, {
                    num = patch_seq,
                    uid = s.uid or "",
                    sf = s.sf,
                    old_dur = math.max(1, s.ef - s.sf),
                    new_dur = math.max(1, nxt.sf - s.sf),
                })
            end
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

    local data = read_resolve_snapshot(false)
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
        sf_file:write(string.format("TIMELINE\t%s\t%s\n", data.tl_uid or "", data.tl_name or ""))
        for _, s in ipairs(subs) do
            sf_file:write(string.format("ANCHOR\t%s\t%d\t%d\n", s.uid or "", s.sf, math.max(1, s.ef - s.sf)))
        end
        for _, p in ipairs(patches) do
            sf_file:write(string.format("PATCH\t%d\t%s\t%d\t%d\t%d\n", p.num, p.uid, p.sf, p.old_dur, p.new_dur))
        end
        sf_file:close()

        local args = string.format('--fill-gaps "%s" "%s" "%s" "%s"', drt_in, drt_out, spec_p, stat_p)
        launch_exe_no_console(exe_p, args, 0)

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
            update_selection_and_preview(saved_idx, true, last_playhead_f)
        end
        itm.lSyncState.Text = string.format("✅ 已补齐 %d 处空隙", #patches)
    else
        itm.lSyncState.Text = "❌ " .. tostring(err_msg or "补齐失败")
    end
end

-- ─────────────── 快捷键助手 IPC 实时消息监听（含多区域实时输入同步） ───────────────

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

local function apply_live_caption_edit(new_text)
    inspector_focus_text = new_text
    if cur_idx >= 1 and cur_idx <= #subs then
        local cur_s = subs[cur_idx]
        cur_s.text = new_text
        if tree_rows[cur_idx] then
            tree_rows[cur_idx].Text[4] = new_text
        end
        -- 同步更新底层 drt_regions 缓存中对应条目，防止下次普通轮询冲掉刚输入的文字
        for _, r in ipairs(drt_regions) do
            if r.track == cur_s.track and r.region == cur_s.region then
                for _, item in ipairs(r.items) do
                    if (cur_s.uid ~= "" and item.uid == cur_s.uid) or (item.sf == cur_s.sf and item.ef == cur_s.ef) then
                        item.text = new_text
                        break
                    end
                end
            end
        end
        update_selection_and_preview(cur_idx, true, last_playhead_f)
    end
end

local function process_ipc_command()
    local seq, raw_cmd = read_ipc_seq_and_cmd()
    if not seq or seq == last_ipc_seq then return end
    last_ipc_seq = seq
    last_ipc_time = os.clock()

    local cmd, payload = raw_cmd:match("^([^|]+)|(.*)$")
    if not cmd then
        cmd = raw_cmd
        payload = nil
    end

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
        if payload and payload ~= "" then
            inspector_focus_text = unescape_tsv(payload)
        end
        local prev_i = cur_idx
        local prev_ph = last_playhead_f
        poll_resolve(false)
        if last_playhead_f == prev_ph and cur_idx == prev_i and #subs > 0 then
            if inspector_focus_text and inspector_focus_text ~= "" then
                local hit_i, in_r = find_sub_at_frame(last_playhead_f)
                if hit_i > 0 and hit_i ~= prev_i then
                    update_selection_and_preview(hit_i, in_r, last_playhead_f)
                    return
                end
            end
            local next_i = math.max(1, math.min(#subs, (cur_idx > 0 and cur_idx or 1) + dir))
            update_selection_and_preview(next_i, true, last_playhead_f)
        end
    elseif cmd == "focus_caption" and payload then
        inspector_focus_text = unescape_tsv(payload)
        if last_playhead_f then
            local hit_i, in_r = find_sub_at_frame(last_playhead_f)
            if hit_i > 0 and hit_i ~= cur_idx then
                update_selection_and_preview(hit_i, in_r, last_playhead_f)
            end
        end
    elseif cmd == "live_caption" and payload then
        apply_live_caption_edit(unescape_tsv(payload))
    elseif cmd == "drt_resync" then
        pending_drt_resync = true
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

function win.On.cbRegion.CurrentIndexChanged(ev)
    if updating_combo then return end
    local idx = (tonumber(itm.cbRegion.CurrentIndex) or 0) + 1
    local chosen = combo_options[idx]
    if chosen and chosen.id and chosen.id ~= selected_filter then
        selected_filter = chosen.id
        last_snap_sig = nil
        poll_resolve(false)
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
    poll_resolve(false)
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
        local in_r = (last_playhead_f and last_playhead_f >= subs[cur_idx].sf and last_playhead_f < subs[cur_idx].ef) or false
        update_preview_card_text(build_concurrent_preview_text(cur_idx, last_playhead_f, in_r))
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
