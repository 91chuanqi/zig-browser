#!/bin/sh
# 一键：生成资产 → 交叉编译 PE32+ GUI exe → 四层校验
set -e
cd "$(dirname "$0")"

if [ -n "$ZIG" ]; then
    :
elif command -v zig >/dev/null 2>&1; then
    ZIG=zig
elif python3 -c "import ziglang" 2>/dev/null; then
    ZIG=$(python3 -c "import ziglang,os;print(os.path.join(os.path.dirname(ziglang.__file__),'zig'))")
else
    echo "安装 Zig 0.14.1 ..."
    python3 -m pip install --quiet ziglang==0.14.1
    ZIG=$(python3 -c "import ziglang,os;print(os.path.join(os.path.dirname(ziglang.__file__),'zig'))")
fi
export ZIG
mkdir -p out

echo "[1/3] 生成编译期资产"
python3 tools/make_assets.py

echo "[2/4] 交叉编译 x86_64-windows-gnu"
"$ZIG" build-exe src/main.zig app.rc \
    -target x86_64-windows-gnu -lkernel32 -luser32 -lgdi32 -lole32 \
    --subsystem windows -O ReleaseSmall -femit-bin=out/极简浏览器.exe

if [ -x /usr/local/bin/chromium ]; then
    echo "[3/4] Chromium 真实交互与画面截图"
    python3 tools/capture.py
else
    echo "[3/4] 跳过画面截图（本机无 chromium）"
fi

echo "[4/4] 四层校验"
python3 tools/verify.py
