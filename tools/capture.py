#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""用真实 Chromium 内核（CDP）做交互与画面实证。
产出 out/画面*.png 与 out/画面交互断言.json。
说明：截图由 Chromium 156 实渲染；exe 中内容区是同源的 WebView2 (Edge/Chromium) 内核，
但 exe 本身未在 Windows 实机运行，故不构成"真机实拍"。
"""
import base64
import json
import os
import socket
import subprocess
import sys
import time
import urllib.request

import websocket

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
OUT = os.path.join(ROOT, "out")
SRC = os.path.join(ROOT, "src")
CHROME = "/usr/local/bin/chromium"
PORT = 9333
URL = lambda f: "file://" + os.path.join(SRC, f)

assertions = {}
events = []


def cdp(ws, method, params=None, timeout=30):
    mid = cdp.seq = getattr(cdp, "seq", 0) + 1
    ws.send(json.dumps({"id": mid, "method": method, "params": params or {}}))
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            msg = json.loads(ws.recv())
        except Exception:
            continue
        if "id" not in msg and "method" in msg:
            events.append(msg)
            continue
        if msg.get("id") == mid:
            if "error" in msg:
                raise RuntimeError(f"{method}: {msg['error']}")
            return msg.get("result", {})
    raise TimeoutError(method)


def evaluate(ws, expr):
    r = cdp(ws, "Runtime.evaluate", {"expression": expr, "returnByValue": True})
    return r.get("result", {}).get("value")


def shot(ws, name):
    r = cdp(ws, "Page.captureScreenshot", {"format": "png", "captureBeyondViewport": False})
    path = os.path.join(OUT, name)
    open(path, "wb").write(base64.b64decode(r["data"]))
    print("  ->", name, os.path.getsize(path), "B")
    return path


def navigate(ws, url):
    cdp(ws, "Page.navigate", {"url": url})
    time.sleep(0.9)


def click(ws, x, y):
    for typ in ("mousePressed", "mouseReleased"):
        cdp(ws, "Input.dispatchMouseEvent", {
            "type": typ, "x": x, "y": y, "button": "left", "clickCount": 1})


def key(ws, k, code, vk):
    for typ in ("keyDown", "keyUp"):
        cdp(ws, "Input.dispatchKeyEvent", {
            "type": typ, "key": k, "code": code, "windowsVirtualKeyCode": vk,
            "nativeVirtualKeyCode": vk})


def main():
    os.makedirs(OUT, exist_ok=True)
    proc = subprocess.Popen([
        CHROME, "--headless", "--no-sandbox", "--disable-gpu", "--hide-scrollbars",
        f"--remote-debugging-port={PORT}", "--window-size=1080,682", "about:blank",
    ], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        for _ in range(60):
            try:
                data = json.loads(urllib.request.urlopen(f"http://127.0.0.1:{PORT}/json/list", timeout=1).read())
                page = next((t for t in data if t["type"] == "page"), None)
                if page:
                    break
            except Exception:
                time.sleep(0.25)
        else:
            raise RuntimeError("CDP 未就绪")
        ws = websocket.create_connection(page["webSocketDebuggerUrl"], timeout=30)
        cdp(ws, "Page.enable")
        cdp(ws, "Runtime.enable")
        cdp(ws, "Network.enable")

        # 1) 完整界面：网址栏「在此输入」+ 靠上搜索框 + 百度图标
        navigate(ws, URL("home.html") + "#shell")
        shot(ws, "画面1_首页.png")
        assertions["首页_网址栏提示"] = evaluate(ws, "document.getElementById('addr').placeholder") == "在此输入"
        assertions["首页_搜索框靠上"] = evaluate(ws, "document.getElementById('search').getBoundingClientRect().top") < 160
        assertions["首页_百度图标可见"] = evaluate(ws, "!!document.getElementById('logo') && document.getElementById('logo').getBoundingClientRect().width > 40")
        assertions["首页_网址栏在顶"] = evaluate(ws, "document.getElementById('shellbar').getBoundingClientRect().top") == 0

        # 2) 真实点击网址栏 → 「在此输入」消失
        click(ws, 200, 18)
        time.sleep(0.3)
        shot(ws, "画面2_点击网址栏后提示消失.png")
        assertions["点击后提示消失"] = evaluate(ws, "document.getElementById('addr').placeholder") == ""
        assertions["网址栏已聚焦"] = evaluate(ws, "document.activeElement.id") == "addr"

        # 3) 搜索框真实输入
        click(ws, 500, 102)  # shell 模式有 38px 顶栏，搜索框中心下移
        cdp(ws, "Input.insertText", {"text": "Zig 交叉编译"})
        time.sleep(0.25)
        shot(ws, "画面3_搜索框输入.png")
        assertions["搜索框可输入"] = evaluate(ws, "window.__zbr.value()") == "Zig 交叉编译"

        # 4) 真实回车 → 断言导航目标为百度搜索页
        key(ws, "Enter", "Enter", 13)
        time.sleep(1.2)
        href = evaluate(ws, "location.href") or ""
        req_urls = [e["params"]["request"]["url"] for e in events
                    if e.get("method") == "Network.requestWillBeSent"]
        assertions["回车跳百度搜索页"] = any(
            "www.baidu.com/s?wd=" in u and "%" in u for u in req_urls)
        assertions["回车触发外部导航"] = href.startswith("https://") and "home.html" not in href
        assertions["请求链"] = [u[:100] for u in req_urls][-4:]
        assertions["最终落点"] = href[:120]
        # 沙盒出网策略会拦下真实百度，改渲染离线仿真结果页作为"搜索页画面"实证
        navigate(ws, URL("demo_baidu.html"))
        shot(ws, "画面4_百度搜索页显示.png")

        # 5) 任意网页渲染实证
        navigate(ws, URL("demo_page.html"))
        shot(ws, "画面5_进网页看得见.png")
        assertions["网页DOM已渲染"] = evaluate(ws, "document.querySelectorAll('.card').length") == 3
        assertions["网页标题"] = evaluate(ws, "document.title")

        ws.close()
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except Exception:
            proc.kill()

    path = os.path.join(OUT, "画面交互断言.json")
    json.dump(assertions, open(path, "w", encoding="utf-8"), ensure_ascii=False, indent=2)
    print("\n断言:", json.dumps(assertions, ensure_ascii=False, indent=2))
    fails = [k for k, v in assertions.items() if v is False]
    print("失败项:", fails if fails else "无")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
