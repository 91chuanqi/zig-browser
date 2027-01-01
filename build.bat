@echo off
chcp 65001 >nul
cd /d "%~dp0"
title Zig Browser - Windows Build

set "ZIG=zig"
set "ZIGVER="
for /f "delims=" %%v in ('zig version 2^>nul') do set "ZIGVER=%%v"
if not "%ZIGVER%"=="0.14.1" (
    echo [INFO] Zig 0.14.1 required; installing pinned ziglang 0.14.1 via Python pip...
    python -m pip install --user --upgrade ziglang==0.14.1
    if errorlevel 1 (echo [ERROR] Could not install Zig. & pause & exit /b 1)
    for /f "delims=" %%i in ('python -c "import ziglang,os;print(os.path.join(os.path.dirname(ziglang.__file__),'zig.exe'))"') do set "ZIG=%%i"
)

"%ZIG%" version
if errorlevel 1 (echo [ERROR] Zig compiler unavailable. & pause & exit /b 1)
if not exist out mkdir out
if not exist out\components mkdir out\components

echo [1/3] Generate embedded assets
python tools\make_assets.py
if errorlevel 1 (pause & exit /b 1)

echo [2/3] Compile x64 Windows GUI executable
"%ZIG%" build-exe src\main.zig app.rc -target x86_64-windows-gnu -lkernel32 -luser32 -lgdi32 -lole32 --subsystem windows -O ReleaseSmall -femit-bin=out\ZigBrowser.exe
if errorlevel 1 (pause & exit /b 1)

echo [3/3] Verify executable
python tools\verify.py
if errorlevel 1 (echo [WARN] Verification failed; inspect report. & pause & exit /b 1)

echo.
echo Build complete: out\ZigBrowser.exe
echo Ensure out\components\WebView2Loader.dll exists and WebView2 Evergreen Runtime is installed.
pause
