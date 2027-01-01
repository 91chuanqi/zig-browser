@echo off
chcp 65001 >nul
cd /d "%~dp0"
echo === Zig Browser build environment ===
where python
python --version
where zig
if errorlevel 1 echo Zig not on PATH; build.bat will try pinned ziglang 0.14.1 via pip.
if exist out\components\WebView2Loader.dll (echo WebView2Loader.dll: present) else (echo WebView2Loader.dll: missing - run get-webview2.bat)
echo.
echo WebView2 Evergreen Runtime is separate from WebView2Loader.dll.
echo Runtime installer: https://go.microsoft.com/fwlink/p/?LinkId=2124703
pause
