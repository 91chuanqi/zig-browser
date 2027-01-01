@echo off
chcp 65001 >nul
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0ΦÄ╖σÅûτ╗äΣ╗╢.ps1"
if errorlevel 1 (
  echo Failed to obtain WebView2Loader.dll.
  echo Install Evergreen Runtime if needed: https://go.microsoft.com/fwlink/p/?LinkId=2124703
  pause
  exit /b 1
)
echo WebView2Loader.dll is ready in out\components.
pause
