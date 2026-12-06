@echo off
set "CSC=C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
set "WPF=C:\Windows\Microsoft.NET\Framework64\v4.0.30319\WPF"
"%CSC%" /nologo /target:winexe /optimize+ /platform:anycpu /win32icon:"%~dp0app.ico" /resource:"%~dp0app.ico,AppIcon.ico" /out:"%~dp0..\ResolveSubHotkeys.exe" /r:System.dll /r:System.Xml.dll /r:System.Drawing.dll /r:System.Windows.Forms.dll /r:System.IO.Compression.dll /r:System.IO.Compression.FileSystem.dll /r:"%WPF%\UIAutomationClient.dll" /r:"%WPF%\UIAutomationTypes.dll" /r:"%WPF%\WindowsBase.dll" "%~dp0ResolveSubHotkeys.cs"
if errorlevel 1 (
    echo [ERROR] Build failed.
) else (
    echo [OK] Built ResolveSubHotkeys.exe successfully.
)
pause
