#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""编译期资产生成：把文本/图片/音频打成自定义容器并 zlib 压缩，供 @embedFile 内嵌。

产物：
  assets/home.bin    原始容器（校验基准，不进 exe）
  assets/home.zlib   压缩字节（由 Zig @embedFile 编译进 exe）
  assets/app.ico     图标（按 PE 规范由 zig rc 注入 .rsrc）
  app.rc
"""
import os
import struct
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
ASSETS = os.path.join(ROOT, "assets")
os.makedirs(ASSETS, exist_ok=True)

# ---- 1. 文本段：启动页配置 ----
text = (
    '{"name":"Zig Browser","engine":"baidu","search":"https://www.baidu.com/s?wd=",'
    '"home_ratio":"1:4","surface":"webview2-component-pending"}\n'
).encode("utf-8")

# ---- 2. 图片段：32x32 32bpp BMP（蓝底白色圆角块，用作未来渲染面占位素材）----
W = H = 32
pixels = bytearray()
for y in range(H):
    for x in range(W):
        # BMP 自下而上存储
        yy = H - 1 - y
        edge = min(x, y, W - 1 - x, H - 1 - yy)
        if edge < 3 and (x < 3 or x > W - 4) and (yy < 3 or yy > H - 4):
            pixels += bytes((0, 0, 0, 0))          # 圆角透明
        elif 10 <= x < 22 and 10 <= yy < 22:
            pixels += bytes((255, 255, 255, 255))  # 白色内芯
        else:
            pixels += bytes((242, 110, 78, 255))   # BGRA 蓝
bmp = struct.pack("<2sIHHI", b"BM", 14 + 40 + len(pixels), 0, 0, 54)
bmp += struct.pack("<IiiHHIIiiII", 40, W, H, 1, 32, 0, len(pixels), 2835, 2835, 0, 0)
bmp += bytes(pixels)

# ---- 3. 音频段：极短 WAV（440Hz 方波，8kHz/8bit/mono，0.05s）----
rate, dur = 8000, 0.05
n = int(rate * dur)
samples = bytes(200 if (i * 440 // rate) % 2 == 0 else 56 for i in range(n))
wav = b"RIFF" + struct.pack("<I", 36 + n) + b"WAVEfmt " + struct.pack(
    "<IHHIIHH", 16, 1, 1, rate, rate, 1, 8
) + b"data" + struct.pack("<I", n) + samples

# ---- 4. 容器：ZBR1 + count + (kind, len, payload) ----
segments = [(b"T", text), (b"I", bmp), (b"A", wav)]
container = b"ZBR1" + struct.pack("<I", len(segments))
for kind, payload in segments:
    container += kind + struct.pack("<I", len(payload)) + payload

with open(os.path.join(ASSETS, "home.bin"), "wb") as f:
    f.write(container)
compressed = zlib.compress(container, 9)
# @embedFile 不能跨出 package root，编译期输入放在 src/ 下
with open(os.path.join(ROOT, "src", "home.zlib"), "wb") as f:
    f.write(compressed)
with open(os.path.join(ASSETS, "home.zlib"), "wb") as f:
    f.write(compressed)

# ---- 5. ICO：ICONDIR + ICONDIRENTRY + BITMAPINFOHEADER(2*H) + XOR + AND ----
icon = struct.pack("<HHH", 0, 1, 1)
xor = bytearray()
for y in range(H):
    for x in range(W):
        yy = H - 1 - y
        edge = min(x, y, W - 1 - x, W - 1 - yy)
        corner = edge < 3 and (x < 3 or x > W - 4) and (yy < 3 or yy > H - 4)
        if corner:
            xor += bytes((0, 0, 0, 0))
        elif 10 <= x < 22 and 10 <= yy < 22:
            xor += bytes((255, 255, 255, 255))
        else:
            xor += bytes((242, 110, 78, 255))
and_mask = bytes((H // 8) * 4 * H)  # 全 0：不透明
dib = struct.pack("<IiiHHIIiiII", 40, W, H * 2, 1, 32, 0, len(xor) + len(and_mask),
                  0, 0, 0, 0) + bytes(xor) + and_mask
icon += struct.pack("<BBBBHHII", W, H, 0, 0, 1, 32, len(dib), 6 + 16) + dib
with open(os.path.join(ASSETS, "app.ico"), "wb") as f:
    f.write(icon)
with open(os.path.join(ROOT, "app.rc"), "w", encoding="ascii") as f:
    f.write('1 ICON "assets/app.ico"\n')

print("container:", len(container), "B, zlib:", len(compressed), "B")
print("segments:", [(k.decode(), len(p)) for k, p in segments])
print("ico:", len(icon), "B")
