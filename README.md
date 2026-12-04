# DaVinci Resolve SubEditor（全免安装版）

> 达芬奇（DaVinci Resolve）实时字幕看板 `SubViewer.lua` + 独立字幕快捷键助手 `ResolveSubHotkeys.exe`  
> **无需安装 Python、无需安装 AutoHotkey，任何 Windows 10 / 11 电脑下载即用！**

## 界面预览

<table>
  <tr>
    <td width="55%">
      <img src="image/image%2001.png" width="100%" alt="达芬奇实时字幕看板" />
    </td>
    <td width="45%">
      <img src="image/image%2002.png" width="100%" alt="独立字幕快捷键助手" />
    </td>
  </tr>
</table>

---

## ✨ 核心亮点

- **零运行环境依赖**：基于达芬奇内置 Lua 引擎 + 原生 .NET 独立 `.exe`，无需配置 Python / AutoHotkey / zstd。
- **全场景统一「上一条 / 下一条」快捷键**：自定义快捷键后（默认 `Enter` / `Shift + Enter`），以下三个区域自动共用同一套快捷键，并支持**长按 `Shift` 连点 `Enter` 连续跳上一条**：
  1. **达芬奇右上角「检查器 → 字幕」输入框内**：秒切上下条字幕，下方字幕看板自动跟随高亮；
  2. **字幕看板顶部「🔍 搜索字幕词」输入框内**：实时显示匹配个数（如 `2 / 5`），按键直接跳上一处 / 下一处匹配项；
  3. **字幕看板下方「全局字幕列表」内**：按键逐行切换字幕并同步移动达芬奇播放头。
- **自适应实时预览卡片**：上方预览看板固定按「列表字号 + 5px」显示，根据字数自动单行 / 两行伸缩，防遮挡。
- **一键补齐空隙**：内置零依赖「补齐空隙」功能，一键消除前后字幕之间的时间间隙并直接写回当前时间线（支持勾选「备份旧时间线」并自动记忆）。
- **静默美观体验**：`ResolveSubHotkeys.exe` 带专属圆角 UI 与软件图标，默认隐藏系统托盘图标，不占任务栏空间。
- **完整的一键安装 & 一键卸载**：双击脚本即可部署或彻底清理（包含后台进程、开机自启注册表项及缓存文件）。

---

## 📦 项目文件说明

| 文件 / 目录 | 说明 |
| :--- | :--- |
| `SubViewer.lua` | 达芬奇实时字幕看板主脚本（部署到达芬奇 `Utility` 目录后从菜单启动） |
| `ResolveSubHotkeys.exe` | 独立字幕快捷键助手可执行程序（免安装，含全局热键同步与补齐空隙引擎） |
| `一键安装到达芬奇.bat` | **一键安装 / 覆盖升级**：双击自动结束旧进程并将 `SubViewer.lua` 与 `ResolveSubHotkeys.exe` 复制到达芬奇 `Utility` 目录 |
| `一键从达芬奇卸载.bat` | **一键卸载清理**：支持「完全卸载（清除配置）」或「保留个人配置卸载」，自动关闭进程、移除开机自启项、删除脚本与临时缓存 |
| `src/` | `ResolveSubHotkeys.exe` 的完整 C# 源码（`ResolveSubHotkeys.cs`）、图标（`app.ico`）与零依赖编译脚本（`build.bat`） |

---

## 🚀 安装与卸载

### 1. 一键安装 / 升级
1. 前往本仓库右侧的 **[Releases](https://github.com/CG-Bai/DaVinci-Resolve-SubEditor/releases)** 下载最新版 `.zip` 压缩包（或点击绿色 `Code` → `Download ZIP`）；
2. 解压到任意文件夹；
3. 双击运行 **`一键安装到达芬奇.bat`**（后续升级新版本时再次双击即可自动覆盖旧文件）。

> 安装目标路径：`%APPDATA%\Blackmagic Design\DaVinci Resolve\Support\Fusion\Scripts\Utility`

### 2. 一键卸载
双击运行 **`一键从达芬奇卸载.bat`**，按提示选择卸载模式即可：
- 输入 `Y`：**完全卸载**（删除脚本与程序、关闭后台进程、清除开机自启项、清理个人配置及临时缓存）；
- 输入 `K`：**仅卸载程序**（保留 `ResolveSubHotkeys.ini` 等个人快捷键与校准配置，方便日后重装）；
- 输入 `N`：取消操作。

---

## 🎯 使用说明

### 1. 在达芬奇中启动
打开 **DaVinci Resolve** → 顶部菜单栏依次点击：  
`Workspace（工作区）` → `Scripts（脚本）` → `Utility` → **`SubViewer`**

### 2. 呼出快捷键助手面板
`ResolveSubHotkeys.exe` **默认隐藏右下角托盘图标**（可在面板中勾选「在任务栏右下角显示托盘图标」重新开启）。  
面板隐藏时，可通过以下任意方式随时呼出：
1. 点击达芬奇字幕看板右上角的 **「⚙ 快捷键」** 按钮；
2. 按全局呼出热键（默认 **`Ctrl + Alt + S`**）；
3. 再次双击运行 `ResolveSubHotkeys.exe`。

### 3. 首次使用建议校准位置
由于不同电脑屏幕分辨率与缩放比例不同，首次在达芬奇中使用快捷键切换检查器字幕时，建议打开快捷键面板按提示进行一次位置校准（校准结果会自动保存在同目录的 `ResolveSubHotkeys.ini` 中）。

### 4. 一键补齐空隙
在字幕看板第二行右侧点击 **「补齐空隙」** 按钮，即可消除前后字幕之间的空隙并直接写回当前时间线；旁边的 **「备份旧时间线」** 勾选状态会自动记忆。

---

## 🛠️ 自行从源码编译（可选）

无需安装 Visual Studio，使用 Windows 10 / 11 自带的 `.NET Framework 4.x` 编译器即可编译：

1. 进入 `src/` 文件夹；
2. 双击运行 `build.bat`，即可重新生成上级目录的 `ResolveSubHotkeys.exe`。

---

## ❓ 常见问题

- **Windows 弹出“已保护你的电脑”（SmartScreen）提示？**  
  由于独立打包的 `.exe` 未购买商业代码签名证书，首次运行可能出现系统提示。点击「更多信息」→「仍要运行」即可；如不放心，也可直接查看 `src/ResolveSubHotkeys.cs` 完整源码后自行运行 `src/build.bat` 编译。
- **卸载后达芬奇菜单里还能看到 `SubViewer`？**  
  如果卸载时达芬奇处于打开状态，重启一次 DaVinci Resolve 后菜单列表即会刷新消失。

---

## 📄 开源协议

本项目基于 [MIT License](./LICENSE) 开源，欢迎 Star、Fork 与反馈建议！
