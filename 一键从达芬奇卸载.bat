@echo off
chcp 65001 >nul
title DaVinci Resolve SubEditor - One-Click Uninstaller

set "BAT_SELF=%~f0"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$src = [System.IO.File]::ReadAllText($env:BAT_SELF, [System.Text.Encoding]::UTF8); $tag = '#__PS_' + 'START__'; $idx = $src.IndexOf($tag); if ($idx -lt 0) { exit 1 }; Invoke-Expression $src.Substring($idx)"
set "ERR=%ERRORLEVEL%"
echo.
pause
exit /b %ERR%

#__PS_START__
$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$utilityDir = Join-Path $env:APPDATA "Blackmagic Design\DaVinci Resolve\Support\Fusion\Scripts\Utility"
$cfgDir     = Join-Path $env:APPDATA "SubEditor"
$tempDir    = $env:TEMP
$regPath    = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
$regName    = "ResolveSubHotkeysWatcher"

Write-Host "================================================================" -ForegroundColor Cyan
Write-Host "  DaVinci Resolve SubEditor V4.3 - 一键卸载工具" -ForegroundColor Cyan
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host ("  目标目录 : {0}" -f $utilityDir) -ForegroundColor DarkGray
Write-Host ""
Write-Host "将执行以下清理操作：" -ForegroundColor Yellow
Write-Host "  1. 结束正在运行的 ResolveSubHotkeys.exe 进程"
Write-Host "  2. 移除开机静默守候注册表启动项 (ResolveSubHotkeysWatcher)"
Write-Host "  3. 删除达芬奇 Utility 目录中的 SubViewer.lua 与 ResolveSubHotkeys.exe"
Write-Host "  4. 清理临时通信与缓存文件 (%TEMP%\resolve_subviewer_ipc.txt 等)"
Write-Host ""
Write-Host "请选择卸载模式：" -ForegroundColor White
Write-Host "  [Y] 完全卸载（连同个人快捷键/校准配置一并清除）" -ForegroundColor Green
Write-Host "  [K] 仅卸载程序（保留 ResolveSubHotkeys.ini 等个人配置，方便日后重装）" -ForegroundColor Cyan
Write-Host "  [N] 取消卸载" -ForegroundColor Gray
Write-Host ""

$choice = (Read-Host "请输入 Y / K / N 并按回车").Trim().ToUpper()
if ($choice -ne "Y" -and $choice -ne "K") {
    Write-Host ""
    Write-Host "[已取消] 未对系统做任何更改。" -ForegroundColor Yellow
    exit 0
}

$removeConfig = ($choice -eq "Y")
Write-Host ""

try {
    # 1. 停止正在运行的进程
    $procs = Get-Process -Name "ResolveSubHotkeys" -ErrorAction SilentlyContinue
    if ($procs) {
        Write-Host "[1/4] 正在关闭运行中的 ResolveSubHotkeys.exe..." -ForegroundColor Yellow
        $procs | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 400
        Write-Host "  [OK] 已关闭后台进程" -ForegroundColor Green
    } else {
        Write-Host "[1/4] 未检测到正在运行的 ResolveSubHotkeys.exe，跳过" -ForegroundColor DarkGray
    }

    # 2. 移除开机自启注册表项
    $hasReg = $false
    if (Test-Path $regPath) {
        $prop = Get-ItemProperty -Path $regPath -Name $regName -ErrorAction SilentlyContinue
        if ($null -ne $prop) { $hasReg = $true }
    }
    if ($hasReg) {
        Remove-ItemProperty -Path $regPath -Name $regName -Force -ErrorAction SilentlyContinue
        Write-Host "[2/4] 已移除开机静默守候注册表启动项 ($regName)" -ForegroundColor Green
    } else {
        Write-Host "[2/4] 未检测到开机启动项，跳过" -ForegroundColor DarkGray
    }

    # 3. 删除达芬奇 Utility 目录中的脚本与程序
    Write-Host "[3/4] 正在清理达芬奇 Utility 脚本目录..." -ForegroundColor Yellow
    $targets = @("SubViewer.lua", "ResolveSubHotkeys.exe")
    if ($removeConfig) {
        $targets += "ResolveSubHotkeys.ini"
    }
    $removedCount = 0
    foreach ($name in $targets) {
        $p = Join-Path $utilityDir $name
        if (Test-Path $p) {
            Remove-Item -Path $p -Force
            Write-Host ("  [OK] 已删除: {0}" -f $name) -ForegroundColor Green
            $removedCount++
        }
    }
    if ($removedCount -eq 0) {
        Write-Host "  [提示] Utility 目录中未找到已安装的 SubEditor 文件" -ForegroundColor DarkGray
    }

    # 4. 清理临时文件与（可选）用户配置目录
    Write-Host "[4/4] 正在清理缓存与配置..." -ForegroundColor Yellow
    $ipcFile = Join-Path $tempDir "resolve_subviewer_ipc.txt"
    if (Test-Path $ipcFile) {
        Remove-Item -Path $ipcFile -Force -ErrorAction SilentlyContinue
        Write-Host "  [OK] 已删除临时通信文件 resolve_subviewer_ipc.txt" -ForegroundColor Green
    }
    $subTemps = @()
    $subTemps += Get-ChildItem -Path $tempDir -Filter "subviewer_gap_*" -ErrorAction SilentlyContinue
    $subTemps += Get-ChildItem -Path $tempDir -Filter "subviewer_reg_*" -ErrorAction SilentlyContinue
    if ($subTemps.Count -gt 0) {
        $subTemps | Remove-Item -Force -ErrorAction SilentlyContinue
        Write-Host ("  [OK] 已清理 {0} 个临时缓存文件" -f $subTemps.Count) -ForegroundColor Green
    }

    if ($removeConfig) {
        if (Test-Path $cfgDir) {
            Remove-Item -Path $cfgDir -Recurse -Force -ErrorAction SilentlyContinue
            Write-Host ("  [OK] 已清除配置目录: {0}" -f $cfgDir) -ForegroundColor Green
        }
    } else {
        Write-Host "  [保留] 已保留个人配置文件（ResolveSubHotkeys.ini 与 %APPDATA%\SubEditor）" -ForegroundColor Cyan
    }

    Write-Host ""
    Write-Host "================================================================" -ForegroundColor Cyan
    Write-Host "  [OK] 卸载完成！SubEditor 已从 DaVinci Resolve 移除。" -ForegroundColor Green
    Write-Host "  （如达芬奇当前已打开，重启达芬奇后菜单项即会消失）" -ForegroundColor DarkGray
    Write-Host "================================================================" -ForegroundColor Cyan
    exit 0
}
catch {
    Write-Host ""
    Write-Host ("[ERROR] 卸载过程中发生错误: {0}" -f $_.Exception.Message) -ForegroundColor Red
    Write-Host "请先关闭 DaVinci Resolve 或检查文件是否被占用后重试。" -ForegroundColor Yellow
    exit 1
}
