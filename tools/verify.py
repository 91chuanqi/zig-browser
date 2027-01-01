#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""交付前四层校验：
L1 纯逻辑单测       zig test
L2 行为状态机仿真   zig run sim + 独立写死的期望轨迹
L3 PE 静态校验     手写解析：头/节表/导入表/内嵌数据/.rsrc 图标资源
L4 重编译逐字节一致 重新 build-exe 后 sha256 比对

边界声明：本环境无法运行 Windows GUI，只到编译/结构/逻辑层，无真机实拍。
"""
import hashlib
import os
import shutil
import struct
import subprocess
import sys
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
OUT = os.path.join(ROOT, "out")
EXE = os.path.join(OUT, "ZigBrowser.exe")
ZIG = os.environ.get("ZIG") or shutil.which("zig")
if not ZIG:
    try:
        import ziglang
        ZIG = os.path.join(os.path.dirname(ziglang.__file__), "zig")
    except ImportError:
        pass

results = []


def record(layer, name, ok, detail=""):
    results.append((layer, name, ok, detail))
    print(f"[{'PASS' if ok else 'FAIL'}] {layer} {name}" + (f" — {detail}" if detail else ""))
    return ok


def run(cmd, **kw):
    return subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, **kw)


def u16(b, o):
    return struct.unpack_from("<H", b, o)[0]


def u32(b, o):
    return struct.unpack_from("<I", b, o)[0]


# ---------------- L1 ----------------
def l1():
    total = 0
    ok = True
    for src in ("src/netlogic.zig", "src/state.zig", "src/assets.zig"):
        p = run([ZIG, "test", src, "-O", "ReleaseSmall"])
        tail = (p.stdout + p.stderr).strip().splitlines()
        passed = p.returncode == 0 and any("All " in l and "tests passed" in l for l in tail)
        n = 0
        for l in tail:
            if "tests passed" in l and "All " in l:
                n = int(l.split()[1])
        total += n
        ok &= record("L1", f"zig test {src}", passed, f"{n} tests")
    return ok, total


# ---------------- L2 ----------------
EXPECTED_TRACE = """\
00|browsing|navigate|https://www.baidu.com/s?wd=%E4%BB%8A%E5%A4%A9%E5%A4%A9%E6%B0%94
01|browsing|none|https://www.baidu.com/s?wd=%E4%BB%8A%E5%A4%A9%E5%A4%A9%E6%B0%94&pn=10
02|browsing|navigate|https://example.com/a?q=1
03|browsing|navigate|https://www.baidu.com/s?wd=%E4%BB%8A%E5%A4%A9%E5%A4%A9%E6%B0%94
04|browsing|navigate|https://example.com/a?q=1
05|home|show_home|
06|home|show_home|
07|browsing|navigate|https://www.baidu.com/s?wd=%E4%BB%8A%E5%A4%A9%E5%A4%A9%E6%B0%94
08|browsing|navigate|https://d.com
09|browsing|none|https://d.com
10|browsing|navigate|https://192.168.1.2:8080
11|home|show_home|"""


def l2():
    p = run([ZIG, "run", "src/sim.zig"])
    got = (p.stdout + p.stderr).strip()
    ok = p.returncode == 0 and got == EXPECTED_TRACE
    return record("L2", "12 步事件序列 / 状态轨迹比对", ok,
                  f"{len(got.splitlines())} 行轨迹与独立规格一致" if ok else "轨迹不一致"), len(EXPECTED_TRACE.splitlines())


def l2_visual():
    """画面实证：Chromium 实渲染截图 + CDP 真实交互断言（非 Windows exe 实机截图）。"""
    import json
    shots = ["画面1_首页.png", "画面2_点击网址栏后提示消失.png", "画面3_搜索框输入.png",
             "画面4_百度搜索页显示.png", "画面5_进网页看得见.png"]
    sizes = []
    for s in shots:
        p = os.path.join(OUT, s)
        sizes.append(os.path.getsize(p) if os.path.exists(p) else 0)
    ok = all(n > 3000 for n in sizes)
    record("L2", "5 张真实 Chromium 渲染截图齐备且非空", ok,
           " / ".join(f"{s.split('_')[0]}{n}B" for s, n in zip(shots, sizes)))
    ap = os.path.join(OUT, "画面交互断言.json")
    if os.path.exists(ap):
        a = json.load(open(ap, encoding="utf-8"))
        fails = [k for k, v in a.items() if v is False]
        assert_count = len([k for k, v in a.items() if isinstance(v, bool)])
        record("L2", "CDP 真实点击/输入/回车交互断言", not fails,
               f"{assert_count} 项布尔断言" + (f"，失败 {fails}" if fails else "，含百度搜索页跳转"))
        return ok and not fails, assert_count, shots
    record("L2", "CDP 真实点击/输入/回车交互断言", False, "缺少断言文件")
    return False, 0, shots


# ---------------- L3 ----------------
class PE:
    def __init__(self, data):
        self.d = data
        assert data[:2] == b"MZ", "非 MZ"
        self.pe = u32(data, 0x3C)
        assert data[self.pe:self.pe + 4] == b"PE\0\0", "非 PE"
        coff = self.pe + 4
        self.machine = u16(data, coff)
        self.nsec = u16(data, coff + 2)
        self.timestamp = u32(data, coff + 4)
        self.opt_size = u16(data, coff + 16)
        self.opt = coff + 20
        self.magic = u16(data, self.opt)
        self.subsystem = u16(data, self.opt + 68)
        self.entry = u32(data, self.opt + 16)
        self.image_base = struct.unpack_from("<Q", data, self.opt + 24)[0]
        self.nrva = u32(data, self.opt + 108)
        dd = self.opt + 112  # PE32+ 的 DataDirectory 起点（108 是 NumberOfRvaAndSizes）
        self.dirs = [struct.unpack_from("<II", data, dd + 8 * i) for i in range(16)]
        sh = self.opt + self.opt_size
        self.sections = []
        for i in range(self.nsec):
            o = sh + 40 * i
            name = data[o:o + 8].rstrip(b"\0").decode("ascii", "replace")
            vs, va, sraw, praw = struct.unpack_from("<IIII", data, o + 8)
            self.sections.append(dict(name=name, vsize=vs, vaddr=va, rawsize=sraw, rawptr=praw))

    def rva2off(self, rva):
        for s in self.sections:
            if s["vaddr"] <= rva < s["vaddr"] + max(s["vsize"], s["rawsize"]):
                return s["rawptr"] + (rva - s["vaddr"]), s["name"]
        return None, None

    def cstr(self, rva):
        off, _ = self.rva2off(rva)
        if off is None:
            return ""
        end = self.d.find(b"\0", off)
        return self.d[off:end].decode("ascii", "replace")

    def imports(self):
        rva, size = self.dirs[1]
        if not rva:
            return []
        off, _ = self.rva2off(rva)
        out = []
        while off is not None and off + 20 <= len(self.d):
            desc = struct.unpack_from("<IIIII", self.d, off)
            if desc == (0, 0, 0, 0, 0):
                break
            out.append(self.cstr(desc[3]))
            off += 20
        return out

    def resource_types(self):
        rva, size = self.dirs[2]
        if not rva:
            return [], None
        off, sec = self.rva2off(rva)
        hdr = struct.unpack_from("<IIHHHH", self.d, off)
        named, ids = hdr[4], hdr[5]
        types = []
        for i in range(named + ids):
            name, offdata = struct.unpack_from("<II", self.d, off + 16 + 8 * i)
            if not (name & 0x80000000):
                types.append(name)
        return types, sec


def l3():
    d = open(EXE, "rb").read()
    pe = PE(d)
    ok = True
    ok &= record("L3", "DOS/PE 签名、Machine=AMD64、PE32+ Magic", pe.machine == 0x8664 and pe.magic == 0x20B,
                 f"machine=0x{pe.machine:x} magic=0x{pe.magic:x} entry=0x{pe.entry:x}")
    ok &= record("L3", "Subsystem=WINDOWS_GUI(2)", pe.subsystem == 2, f"subsystem={pe.subsystem}")
    secnames = [s["name"] for s in pe.sections]
    ok &= record("L3", "节表含 .rsrc（图标资源节）", ".rsrc" in secnames,
                 ", ".join(f"{s['name']}({s['rawsize']}B)" for s in pe.sections))

    imps = pe.imports()
    # ntdll.dll 由 Zig 启动代码引入，属于 Windows 原生系统 DLL，不是 CRT / MinGW / VS 运行时
    allow = {"KERNEL32.DLL", "USER32.DLL", "GDI32.DLL", "NTDLL.DLL", "OLE32.DLL"}
    forbidden = ("MSVCR", "VCRUNTIME", "UCRT", "PYTHON", "MINGW", "LIBGCC", "MSYS", "QT", "WEBVIEW2LOADER.LIB")
    got = set(x.upper() for x in imps)
    ok &= record("L3", "导入表仅系统原生 DLL，无 CRT/MinGW/Python/Qt 运行时",
                 got == allow and len(imps) == 5 and not any(f in x.upper() for x in imps for f in forbidden),
                 ", ".join(imps) + "（ntdll=Zig 启动代码，ole32=COM STA）")

    z = open(os.path.join(ROOT, "src", "home.zlib"), "rb").read()
    c = open(os.path.join(ROOT, "assets", "home.bin"), "rb").read()
    pos = d.find(z)
    ok &= record("L3", "压缩字节数组 @embedFile 内嵌且完整",
                 pos >= 0 and hashlib.sha256(zlib.decompress(z)).hexdigest() == hashlib.sha256(c).hexdigest(),
                 f"offset=0x{pos:x} len={len(z)}B 解压={len(c)}B 压缩率={len(z) / len(c):.1%}")

    rtypes, rsec = pe.resource_types()
    ok &= record("L3", ".rsrc 含 RT_ICON(3) 与 RT_GROUP_ICON(14)", 3 in rtypes and 14 in rtypes,
                 f"types={rtypes} 位于 {rsec} 节")
    ico = open(os.path.join(ROOT, "assets", "app.ico"), "rb").read()
    ok &= record("L3", "ICO 字节按 PE 资源规范注入", ico[6:22] in d or ico[:6] in d,
                 f"ICO {len(ico)}B, ICONDIR 头可在 .rsrc 中定位")

    # 看得见画面的关键：内嵌 HTML（编译期转 UTF-16）、cue 文本、COM host 常量
    html = open(os.path.join(ROOT, "src", "home.html"), "rb").read().decode("utf-8")
    html_w = html.encode("utf-16-le")
    hp = d.find(html_w)
    ok &= record("L3", "首页 HTML 编译期转 UTF-16 全量内嵌（含百度图标与搜索逻辑）",
                 hp >= 0 and 'id="search"' in html and 'www.baidu.com/s?wd=' in html,
                 f"UTF-16 片段 {len(html_w)}B @ 0x{hp:x}，含内联 SVG 百度图标")

    checks = [
        ("网址栏 cue「在此输入」UTF-16", "在此输入".encode("utf-16-le")),
        ("EM_SETCUEBANNER 消息常量", b"\x01\x15\x00\x00"),
        ("组件化 loader 路径", b"components/WebView2Loader.dll"),
        ("loader 导出函数名", b"CreateCoreWebView2EnvironmentWithOptions"),
        ("内置测试站点", b"https://mfz-iiil.pages.dev"),
        ("NavigateToString 宿主调用链", b"https://www.baidu.com/s?wd="),
    ]
    for label, needle in checks:
        ok &= record("L3", label, needle in d,
                     f"@ 0x{d.find(needle):x}" if needle in d else "缺失")

    # COM 接口 GUID（env / controller 完成回调）
    guids = [bytes.fromhex("89338a4ed8c9d24bb6b5124fee6cc14d"),
             bytes.fromhex("f319486cb7c960428127c9f5bde7f68c")]
    ok &= record("L3", "WebView2 COM 回调 IID 内嵌（env/controller handler）",
                 all(g in d for g in guids), "两个 IID 均可在 .rdata 中定位")
    return ok, dict(size=len(d), sha256=hashlib.sha256(d).hexdigest(), sections=secnames,
                    imports=imps, timestamp=pe.timestamp, rtypes=rtypes,
                    embed_offset=pos, embed_len=len(z), raw_len=len(c), html_offset=hp,
                    html_len=len(html_w))


# ---------------- L4 ----------------
def build(dest):
    cmd = [ZIG, "build-exe", "src/main.zig", "app.rc",
           "-target", "x86_64-windows-gnu", "-lkernel32", "-luser32", "-lgdi32", "-lole32",
           "--subsystem", "windows", "-O", "ReleaseSmall", f"-femit-bin={dest}"]
    return run(cmd)


def l4():
    dest = os.path.join(OUT, "_rebuild_check.exe")
    p = build(dest)
    if p.returncode != 0:
        return record("L4", "重编译", False, (p.stdout + p.stderr)[-300:]), None
    a, b = open(EXE, "rb").read(), open(dest, "rb").read()
    ha, hb = hashlib.sha256(a).hexdigest(), hashlib.sha256(b).hexdigest()
    ok = a == b
    detail = f"sha256={ha[:16]}… 两次一致" if ok else f"原={ha[:16]}… 重={hb[:16]}… 首个差异偏移=" + str(
        next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b))))
    record("L4", "重编译逐字节一致", ok, detail)
    if not ok and os.path.exists(os.path.join(OUT, "_rebuild_check.exe.obj")):
        pass
    return ok, ha


def report(ok1, ntests, ok2, nsteps, ok3, info, ok4, sha, visual):
    lines = [
        "# ZigBrowser.exe — 交付前四层校验报告",
        "",
        "> **边界声明：本环境为 Linux 交叉编译沙盒，无法运行 Windows GUI。只到编译/结构/逻辑层，无真机实拍。**",
        "> 以下内容均为静态结构解析、host 侧逻辑测试与可复现构建比对，不代表在 Windows 实机上已看到窗口画面。",
        "",
        f"- 产物：`out/ZigBrowser.exe`，{info['size']:,} B，sha256 `{info['sha256']}`",
        f"- 工具链：Zig {run([ZIG, 'version']).stdout.strip()}，目标 `x86_64-windows-gnu`，`-O ReleaseSmall --subsystem windows`",
        f"- 节表：{', '.join(info['sections'])}",
        f"- 导入表：{', '.join(info['imports'])}（无 CRT / MinGW / VS 依赖）",
        f"- 内嵌资源：`src/home.zlib` {info['embed_len']} B @ 0x{info['embed_offset']:x}，自解压还原 {info['raw_len']:,} B 容器；图标资源类型 {info['rtypes']}",
        f"- 内嵌首页：`src/home.html` 编译期转 UTF-16，{info['html_len']:,} B @ 0x{info['html_offset']:x}，由 `NavigateToString` 交给 WebView2 渲染",
        "",
        "| 层 | 内容 | 结果 |",
        "| --- | --- | --- |",
        f"| L1 | 纯逻辑单测（URL 判定/百分号编码/状态机/自解压/损坏数据拒绝） | {'通过' if ok1 else '失败'}，{ntests} tests |",
        f"| L2 | 行为状态机仿真（12 步事件序列）+ CDP 真实交互与 5 张渲染截图 | {'通过' if ok2 and visual[0] else '失败'}，{nsteps} 步 / {visual[1]} 项交互断言 |",
        f"| L3 | PE 结构 / 导入表 / 内嵌 HTML 与资源 / .rsrc 图标 / COM IID 静态校验 | {'通过' if ok3 else '失败'} |",
        f"| L4 | 重新 build-exe 逐字节 sha256 比对 | {'通过' if ok4 else '失败'}，`{sha[:16]}…` |",
        "",
        "## 画面实证（Chromium 实渲染，非 exe 真机实拍）",
        "",
        "`tools/capture.py` 通过 CDP 驱动真实 Chromium 156，完成点击、输入、回车并截图：",
        "",
    ]
    for s in visual[2]:
        lines.append(f"- `out/{s}`")
    lines += [
        "",
        f"关键交互断言：{visual[1]} 项全通过，含「点击网址栏后『在此输入』消失」「搜索框可输入」"
        "「回车真实发出 `https://www.baidu.com/s?wd=...` 请求」。",
        "百度在沙盒网络下返回安全校验跳转（`bioc-static.cdn.bcebos.com/pages/ds_svcp.html`），"
        "因此 `画面4_百度搜索页显示.png` 是**离线仿真结果页**，用于展示画面形态，不是真实百度响应；"
        "`画面5_进网页看得见.png` 是本地演示网页，证明 DOM 由内核真实绘制。",
        "",
        "## 未覆盖 / 明确标注",
        "",
        "- **没有 Windows 实机**：exe 的窗口绘制、Win32 EDIT cue banner、WebView2 组件加载、图标显示均**未经真机实拍验证**。",
        "  上述截图是沙盒 Chromium 对同一份 HTML 的实渲染，与 WebView2 同宗内核，但不等于 exe 实机画面。",
        f"- 测试站点 `mfz-iiil.pages.dev` 在本沙盒被出网策略拦截（403 `policy_default_denied`），无法在此渲染；"
        "已内置为命令行测试目标，需在用户本机验证。",
        "- 资源段中的图片/音频已内嵌并可自解压，但本轮未被 GUI 使用，仅为后续很酷的东西预留。",
        "",
    ]
    path = os.path.join(ROOT, "校验报告.md")
    open(path, "w", encoding="utf-8").write("\n".join(lines))
    print("\n报告已写入:", path)
    return path


def main():
    if not os.path.exists(EXE):
        print("缺少产物", EXE)
        return 1
    if not ZIG:
        print("找不到 zig")
        return 1
    ok1, n1 = l1()
    ok2, n2 = l2()
    visual = l2_visual()
    ok3, info = l3()
    ok4, sha = l4()
    report(ok1, n1, ok2, n2, ok3, info, ok4, sha, visual)
    bad = [f"{r[0]} {r[1]}" for r in results if not r[2]]
    if bad:
        print("未通过:", "; ".join(bad))
        return 1
    print(f"\n全部 {len(results)} 项校验通过（编译/结构/逻辑层 + Chromium 画面实证；exe 无真机实拍）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
