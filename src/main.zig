//! Zig Browser — Windows + WebView2 浏览器原型。
//! Win32 只负责一根网址栏（EM_SETCUEBANNER 显示「在此输入」，点击即消失）；
//! 其余画面全部交给 WebView2（Edge 内核）：首页 HTML、百度搜索页、任意网页。
//! Zig 交叉编译 x86_64-windows-gnu，无需 CRT / MinGW / VS，组件化加载 WebView2Loader.dll。
const std = @import("std");
const net = @import("netlogic.zig");
const assets = @import("assets.zig");

// ---------------- Win32 ABI ----------------
const HWND = *anyopaque;
const HINSTANCE = *anyopaque;
const HICON = *anyopaque;
const HCURSOR = *anyopaque;
const HBRUSH = *anyopaque;
const HGDIOBJ = *anyopaque;
const WPARAM = usize;
const LPARAM = isize;
const LRESULT = isize;
const ATOM = u16;
const WNDPROC = *const fn (HWND, u32, WPARAM, LPARAM) callconv(.winapi) LRESULT;
const HRESULT = i32;

extern "kernel32" fn GetModuleHandleA(?[*:0]const u8) callconv(.winapi) ?HINSTANCE;
extern "kernel32" fn GetCommandLineA() callconv(.winapi) [*:0]const u8;
extern "kernel32" fn LoadLibraryA([*:0]const u8) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetProcAddress(*anyopaque, [*:0]const u8) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn OutputDebugStringA([*:0]const u8) callconv(.winapi) void;
extern "ole32" fn CoInitializeEx(?*anyopaque, u32) callconv(.winapi) HRESULT;
extern "ole32" fn CoUninitialize() callconv(.winapi) void;
extern "user32" fn MessageBoxW(?HWND, [*:0]const u16, [*:0]const u16, u32) callconv(.winapi) i32;

extern "user32" fn RegisterClassExA(*const WNDCLASSEXA) callconv(.winapi) ATOM;
extern "user32" fn CreateWindowExA(u32, [*:0]const u8, [*:0]const u8, u32, i32, i32, i32, i32, ?HWND, ?*anyopaque, ?HINSTANCE, ?*anyopaque) callconv(.winapi) ?HWND;
extern "user32" fn ShowWindow(HWND, i32) callconv(.winapi) i32;
extern "user32" fn UpdateWindow(HWND) callconv(.winapi) i32;
extern "user32" fn GetMessageA(*MSG, ?HWND, u32, u32) callconv(.winapi) i32;
extern "user32" fn TranslateMessage(*const MSG) callconv(.winapi) i32;
extern "user32" fn DispatchMessageA(*const MSG) callconv(.winapi) LRESULT;
extern "user32" fn DefWindowProcA(HWND, u32, WPARAM, LPARAM) callconv(.winapi) LRESULT;
extern "user32" fn PostQuitMessage(i32) callconv(.winapi) void;
extern "user32" fn SetWindowTextA(HWND, [*:0]const u8) callconv(.winapi) i32;
extern "user32" fn GetWindowTextA(HWND, [*]u8, i32) callconv(.winapi) i32;
extern "user32" fn SetWindowLongPtrA(HWND, i32, isize) callconv(.winapi) isize;
extern "user32" fn CallWindowProcA(WNDPROC, HWND, u32, WPARAM, LPARAM) callconv(.winapi) LRESULT;
extern "user32" fn GetParent(HWND) callconv(.winapi) ?HWND;
extern "user32" fn SendMessageA(HWND, u32, WPARAM, LPARAM) callconv(.winapi) LRESULT;
extern "user32" fn SendMessageW(HWND, u32, WPARAM, LPARAM) callconv(.winapi) LRESULT;
extern "user32" fn SetFocus(?HWND) callconv(.winapi) ?HWND;
extern "user32" fn MoveWindow(HWND, i32, i32, i32, i32, i32) callconv(.winapi) i32;
extern "user32" fn GetClientRect(HWND, *RECT) callconv(.winapi) i32;
extern "user32" fn LoadIconA(?HINSTANCE, [*:0]const u8) callconv(.winapi) ?HICON;
extern "user32" fn LoadCursorA(?HINSTANCE, [*:0]const u8) callconv(.winapi) ?HCURSOR;
extern "gdi32" fn GetStockObject(i32) callconv(.winapi) ?HGDIOBJ;
extern "gdi32" fn CreateSolidBrush(u32) callconv(.winapi) ?HBRUSH;
extern "gdi32" fn SetTextColor(*anyopaque, u32) callconv(.winapi) u32;
extern "gdi32" fn SetBkColor(*anyopaque, u32) callconv(.winapi) u32;

const WNDCLASSEXA = extern struct {
    cbSize: u32, style: u32, lpfnWndProc: WNDPROC, cbClsExtra: i32, cbWndExtra: i32,
    hInstance: HINSTANCE, hIcon: ?HICON, hCursor: ?HCURSOR, hbrBackground: ?HBRUSH,
    lpszMenuName: ?[*:0]const u8, lpszClassName: [*:0]const u8, hIconSm: ?HICON,
};
const POINT = extern struct { x: i32, y: i32 };
const RECT = extern struct { left: i32, top: i32, right: i32, bottom: i32 };
const MSG = extern struct {
    hwnd: ?HWND, message: u32, wParam: WPARAM, lParam: LPARAM,
    time: u32, pt: POINT, lPrivate: u32,
};
comptime {
    if (@sizeOf(MSG) != 48) @compileError("MSG ABI 布局不匹配 x86_64 Windows");
    if (@sizeOf(WNDCLASSEXA) != 80) @compileError("WNDCLASSEXA ABI 布局不匹配");
    if (@sizeOf(RECT) != 16) @compileError("RECT ABI 布局不匹配");
}

// ---------------- 常量 ----------------
const WS_OVERLAPPEDWINDOW: u32 = 0x00CF0000;
const WS_CHILD: u32 = 0x40000000;
const WS_VISIBLE: u32 = 0x10000000;
const WS_BORDER: u32 = 0x00800000;
const SS_LEFT: u32 = 0x00000000;
const SS_NOTIFY: u32 = 0x00000100;
const ES_AUTOHSCROLL: u32 = 0x0080;
const SW_SHOW: i32 = 5;
const WM_CREATE: u32 = 0x0001;
const WM_DESTROY: u32 = 0x0002;
const WM_SIZE: u32 = 0x0005;
const WM_COMMAND: u32 = 0x0111;
const WM_CTLCOLOREDIT: u32 = 0x0133;
const WM_CTLCOLORSTATIC: u32 = 0x0138;
const WM_SETFONT: u32 = 0x0030;
const WM_KEYDOWN: u32 = 0x0100;
const WM_APP_NAV: u32 = 0x8001;
const WM_APP_HOME: u32 = 0x8002;
const VK_RETURN: u32 = 0x0D;
const VK_ESCAPE: u32 = 0x1B;
const GWLP_WNDPROC: i32 = -4;
const EM_SETCUEBANNER: u32 = 0x1501;
const DEFAULT_GUI_FONT: i32 = 17;
const WHITE_BRUSH: i32 = 0;
const COLOR_BG_DARK: u32 = 0x00232220;
const COLOR_PANEL: u32 = 0x002B2D31;
const COLOR_TEXT: u32 = 0x00E6E6E6;
const COLOR_MUTED: u32 = 0x00B8BBC2;
const SIDEBAR_W: i32 = 176;
const MENU_W: i32 = 58;
const MENU_ID: usize = 1001;
const IDC_ARROW: usize = 32512;
const URLBAR_H: i32 = 50;
const COINIT_APARTMENTTHREADED: u32 = 0x2;
const S_OK: HRESULT = 0;
const E_NOINTERFACE: HRESULT = @bitCast(@as(u32, 0x80004002));
const TEST_SITE = "https://mfz-iiil.pages.dev";

// ---------------- COM 辅助 ----------------
const GUID = extern struct { a: u32, b: u16, c: u16, d: [8]u8 };
const IID_IUNKNOWN = GUID{ .a = 0, .b = 0, .c = 0, .d = .{ 0xC0, 0, 0, 0, 0, 0, 0, 0x46 } };
const IID_ENV_HANDLER = GUID{ .a = 0x4e8a3389, .b = 0xc9d8, .c = 0x4bd2, .d = .{ 0xb6, 0xb5, 0x12, 0x4f, 0xee, 0x6c, 0xc1, 0x4d } };
const IID_CTRL_HANDLER = GUID{ .a = 0x6c4819f3, .b = 0xc9b7, .c = 0x4260, .d = .{ 0x81, 0x27, 0xc9, 0xf5, 0xbd, 0xe7, 0xf6, 0x8c } };

fn guidEq(a: *const GUID, b: *const GUID) bool {
    return a.a == b.a and a.b == b.b and a.c == b.c and
        std.mem.eql(u8, &a.d, &b.d);
}

/// 从 COM 对象取 vtable 第 idx 项并转成具体函数指针类型。
fn method(comptime F: type, obj: *anyopaque, idx: usize) F {
    const vtbl_ptr: *const *const anyopaque = @ptrCast(@alignCast(obj));
    const tbl: [*]const *const anyopaque = @ptrCast(@alignCast(vtbl_ptr.*));
    return @ptrCast(tbl[idx]);
}

const FnQI = *const fn (*Handler, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT;
const FnRef = *const fn (*Handler) callconv(.winapi) u32;
const FnInvoke = *const fn (*Handler, HRESULT, ?*anyopaque) callconv(.winapi) HRESULT;
const HandlerVtbl = extern struct { qi: FnQI, add: FnRef, release: FnRef, invoke: FnInvoke };

const Handler = extern struct {
    vtbl: *const HandlerVtbl,
    refs: i32 = 1,
    kind: i32,
};

fn hQueryInterface(self: *Handler, iid: *const GUID, out: *?*anyopaque) callconv(.winapi) HRESULT {
    const own = switch (self.kind) {
        1 => &IID_ENV_HANDLER,
        else => &IID_CTRL_HANDLER,
    };
    if (guidEq(iid, &IID_IUNKNOWN) or guidEq(iid, own)) {
        out.* = @ptrCast(self);
        _ = hAddRef(self);
        return S_OK;
    }
    out.* = null;
    return E_NOINTERFACE;
}
fn hAddRef(self: *Handler) callconv(.winapi) u32 {
    self.refs += 1;
    return @intCast(self.refs);
}
fn hRelease(self: *Handler) callconv(.winapi) u32 {
    self.refs -= 1;
    return @intCast(self.refs);
}

// ---------------- 全局 UI 状态（单线程 STA） ----------------
var g_main: ?HWND = null;
var g_urlbar: ?HWND = null;
var g_sidebar: ?HWND = null;
var g_sidebar_toggle: ?HWND = null;
var g_sidebar_visible: bool = true;
var g_dark_brush: ?HBRUSH = null;
var g_panel_brush: ?HBRUSH = null;
var g_edit_orig: WNDPROC = undefined;
var g_webview: ?*anyopaque = null;
var g_controller: ?*anyopaque = null;
var g_start_url: [net.MAX_URL]u8 = undefined;
var g_start_url_len: usize = 0;
var g_asset_buf: [assets.MAX_DECOMPRESSED]u8 = undefined;
var g_segs: [assets.MAX_SEGMENTS]assets.Segment = undefined;
var g_seg_count: usize = 0;

var h_env = Handler{ .vtbl = &vtbl_env, .kind = 1 };
var h_ctrl = Handler{ .vtbl = &vtbl_ctrl, .kind = 2 };
const vtbl_env = HandlerVtbl{ .qi = hQueryInterface, .add = hAddRef, .release = hRelease, .invoke = envCreated };
const vtbl_ctrl = HandlerVtbl{ .qi = hQueryInterface, .add = hAddRef, .release = hRelease, .invoke = ctrlCreated };

fn debug(msg: [*:0]const u8) void {
    OutputDebugStringA(msg);
}

// ---------------- UTF-8 → UTF-16（运行时 & 编译期） ----------------
fn utf16Len(s: []const u8) usize {
    @setEvalBranchQuota(200_000);
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const l = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        i += l;
        n += 1;
    }
    return n;
}

fn toWide(buf: []u16, s: []const u8) ?[*:0]u16 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len and n + 1 < buf.len) {
        const l = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        if (i + l > s.len) break;
        const cp = std.unicode.utf8Decode(s[i .. i + l]) catch {
            i += l;
            continue;
        };
        buf[n] = @truncate(cp); // 界面字符串均在 BMP 内
        n += 1;
        i += l;
    }
    buf[n] = 0;
    return @ptrCast(buf[0..n :0]);
}

fn wideConst(comptime s: []const u8) [utf16Len(s):0]u16 {
    @setEvalBranchQuota(200_000);
    var out: [utf16Len(s):0]u16 = undefined;
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (n += 1) {
        const l = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        const cp = std.unicode.utf8Decode(s[i .. i + l]) catch 0xFFFD;
        out[n] = @truncate(cp);
        i += l;
    }
    out[n] = 0;
    return out;
}

const HOME_HTML_W = wideConst(@embedFile("home.html"));
const CUE_W = wideConst("在此输入");
const MSG_NO_RUNTIME = "缺少 WebView2 组件：请把 WebView2Loader.dll 放到 components/ 目录，并安装 Edge WebView2 Runtime。\n" ++
    "测试站点可命令行传入：ZigBrowser.exe " ++ TEST_SITE;
const MSG_TITLE = "Zig Browser";
const MSG_NO_RUNTIME_W = wideConst(MSG_NO_RUNTIME);
const MSG_TITLE_W = wideConst(MSG_TITLE);

fn noRuntimeBox() void {
    _ = MessageBoxW(g_main, &MSG_NO_RUNTIME_W, &MSG_TITLE_W, 0x10);
}

fn zbuf(comptime s: [:0]const u8) [*:0]const u8 { return s; }
fn zMut(buf: []u8, s: []const u8) [*:0]u8 {
    const n = @min(s.len, buf.len - 1);
    @memcpy(buf[0..n], s[0..n]);
    buf[n] = 0;
    return @ptrCast(buf[0..n :0]);
}

// ---------------- WebView2 调用 ----------------
fn navigate(url: []const u8) void {
    const wv = g_webview orelse return;
    var buf: [net.MAX_URL + 1]u16 = undefined;
    const p = toWide(&buf, url) orelse return;
    const F = *const fn (*anyopaque, [*:0]const u16) callconv(.winapi) HRESULT;
    _ = method(F, wv, 5)(wv, p); // ICoreWebView2::Navigate
}

fn showHome() void {
    const wv = g_webview orelse return;
    const F = *const fn (*anyopaque, [*:0]const u16) callconv(.winapi) HRESULT;
    _ = method(F, wv, 6)(wv, &HOME_HTML_W); // ICoreWebView2::NavigateToString
    _ = SetWindowTextA(g_urlbar.?, "");
    _ = SetFocus(g_urlbar.?);
}

fn envCreated(_: *Handler, hr: HRESULT, result: ?*anyopaque) callconv(.winapi) HRESULT {
    if (hr < 0 or result == null) {
        debug("ZBR: WebView2 Environment 创建失败\n");
        noRuntimeBox();
        return S_OK;
    }
    const F = *const fn (*anyopaque, HWND, *Handler) callconv(.winapi) HRESULT;
    const r = method(F, result.?, 3)(result.?, g_main.?, &h_ctrl); // CreateCoreWebView2Controller
    if (r < 0) debug("ZBR: CreateCoreWebView2Controller 失败\n");
    return S_OK;
}

fn ctrlCreated(_: *Handler, hr: HRESULT, result: ?*anyopaque) callconv(.winapi) HRESULT {
    if (hr < 0 or result == null) {
        debug("ZBR: WebView2 Controller 创建失败\n");
        return S_OK;
    }
    const ctrl = result.?;
    g_controller = ctrl;
    // ICoreWebView2Controller::CoreWebView2 (vtable 25)
    const FGet = *const fn (*anyopaque, *?*anyopaque) callconv(.winapi) HRESULT;
    var wv: ?*anyopaque = null;
    if (method(FGet, ctrl, 25)(ctrl, &wv) >= 0 and wv != null) g_webview = wv;
    // SetIsVisible (4)
    const FVis = *const fn (*anyopaque, i32) callconv(.winapi) HRESULT;
    _ = method(FVis, ctrl, 4)(ctrl, 1);
    updateWebViewBounds();

    if (g_webview == null) return S_OK;
    if (g_start_url_len > 0) {
        navigate(g_start_url[0..g_start_url_len]);
    } else {
        showHome();
    }
    return S_OK;
}

fn initWebView2() bool {
    var lib = LoadLibraryA("components/WebView2Loader.dll");
    if (lib == null) lib = LoadLibraryA("WebView2Loader.dll");
    if (lib == null) {
        debug("ZBR: 未找到 WebView2Loader.dll\n");
        noRuntimeBox();
        return false;
    }
    const p = GetProcAddress(lib.?, "CreateCoreWebView2EnvironmentWithOptions") orelse {
        debug("ZBR: loader 缺少导出函数\n");
        return false;
    };
    const F = *const fn (?[*:0]const u16, ?[*:0]const u16, ?*anyopaque, *Handler) callconv(.winapi) HRESULT;
    const create: F = @ptrCast(p);
    const hr = create(null, null, null, &h_env); // Evergreen Runtime，默认用户数据目录
    if (hr < 0) {
        debug("ZBR: CreateCoreWebView2EnvironmentWithOptions 失败\n");
        return false;
    }
    return true;
}

// ---------------- 窗口 ----------------
/// 让 WebView2 内容区始终填满地址栏下方的客户区。
/// Controller 可能晚于 WM_SIZE 异步创建，因此每次布局和创建完成时都调用。
fn updateWebViewBounds() void {
    const ctrl = g_controller orelse return;
    const main = g_main orelse return;
    var r: RECT = undefined;
    if (GetClientRect(main, &r) == 0) return;

    const left = if (g_sidebar_visible) SIDEBAR_W else 0;
    const width = @max(0, r.right - r.left - left);
    const height = @max(0, r.bottom - r.top - URLBAR_H);
    const bounds = RECT{
        .left = left,
        .top = URLBAR_H,
        .right = left + width,
        .bottom = URLBAR_H + height,
    };
    const FBnd = *const fn (*anyopaque, RECT) callconv(.winapi) HRESULT;
    _ = method(FBnd, ctrl, 6)(ctrl, bounds);
}

fn layout() void {
    const main = g_main orelse return;
    var r: RECT = undefined;
    if (GetClientRect(main, &r) == 0) return;

    const width = @max(0, r.right - r.left);
    const height = @max(0, r.bottom - r.top);
    const left: i32 = if (g_sidebar_visible) SIDEBAR_W else 0;
    const content_width = @max(0, width - left);

    if (g_sidebar) |sidebar| {
        _ = MoveWindow(sidebar, 0, 0, if (g_sidebar_visible) SIDEBAR_W else 0, height, 1);
    }
    if (g_sidebar_toggle) |toggle| {
        _ = MoveWindow(toggle, left + 10, 8, MENU_W, 34, 1);
        _ = SetWindowTextA(toggle, if (g_sidebar_visible) "HIDE" else "MENU");
    }
    if (g_urlbar) |urlbar| {
        _ = MoveWindow(urlbar, left + MENU_W + 18, 8, @max(80, content_width - MENU_W - 30), 34, 1);
    }
    updateWebViewBounds();
}

fn editProc(hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) callconv(.winapi) LRESULT {
    if (msg == WM_KEYDOWN) {
        const vk: u32 = @truncate(wp);
        if (vk == VK_RETURN or vk == VK_ESCAPE) {
            if (GetParent(hwnd)) |parent| {
                _ = SendMessageA(parent, if (vk == VK_ESCAPE) WM_APP_HOME else WM_APP_NAV, 0, 0);
            }
            return 0;
        }
    }
    return CallWindowProcA(g_edit_orig, hwnd, msg, wp, lp);
}

fn wndProc(hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) callconv(.winapi) LRESULT {
    switch (msg) {
        WM_CREATE => {
            const hInst = GetModuleHandleA(null).?;
            g_sidebar = CreateWindowExA(0, "STATIC",
                "Z I G   B R O W S E R\r\n\r\nWORKSPACE\r\n\r\n  HOME\r\n\r\n  BOOKMARKS\r\n\r\n  HISTORY\r\n\r\n  DOWNLOADS\r\n\r\n\r\nLIBRARY\r\n\r\n  SETTINGS",
                WS_CHILD | WS_VISIBLE | SS_LEFT,
                0, 0, SIDEBAR_W, 500, hwnd, null, hInst, null);
            g_sidebar_toggle = CreateWindowExA(0, "STATIC", "HIDE",
                WS_CHILD | WS_VISIBLE | SS_NOTIFY,
                0, 0, MENU_W, 34, hwnd, @ptrFromInt(MENU_ID), hInst, null);
            g_urlbar = CreateWindowExA(0, "EDIT", "", WS_CHILD | WS_VISIBLE | ES_AUTOHSCROLL,
                0, 0, 1, 1, hwnd, null, hInst, null);

            const font = GetStockObject(DEFAULT_GUI_FONT);
            if (font) |f| {
                if (g_urlbar) |e| _ = SendMessageA(e, WM_SETFONT, @intFromPtr(f), 1);
                if (g_sidebar) |side| _ = SendMessageA(side, WM_SETFONT, @intFromPtr(f), 1);
                if (g_sidebar_toggle) |toggle| _ = SendMessageA(toggle, WM_SETFONT, @intFromPtr(f), 1);
            }
            if (g_urlbar) |e| {
                _ = SendMessageW(e, EM_SETCUEBANNER, 1, @bitCast(@intFromPtr(&CUE_W)));
                const prev = SetWindowLongPtrA(e, GWLP_WNDPROC, @bitCast(@intFromPtr(&editProc)));
                g_edit_orig = @ptrFromInt(@as(usize, @bitCast(prev)));
            }
            layout();
            return 0;
        },
        WM_COMMAND => {
            if (@as(usize, @truncate(wp)) == MENU_ID) {
                g_sidebar_visible = !g_sidebar_visible;
                layout();
                return 0;
            }
        },
        WM_CTLCOLOREDIT, WM_CTLCOLORSTATIC => {
            const hdc: *anyopaque = @ptrFromInt(wp);
            _ = SetTextColor(hdc, if (msg == WM_CTLCOLOREDIT) COLOR_TEXT else COLOR_MUTED);
            _ = SetBkColor(hdc, COLOR_PANEL);
            if (g_panel_brush) |brush| return @intCast(@intFromPtr(brush));
        },
        WM_SIZE => {
            layout();
            return 0;
        },
        WM_APP_NAV => {
            var raw: [net.MAX_URL]u8 = undefined;
            const n = GetWindowTextA(g_urlbar.?, &raw, net.MAX_URL);
            var out: [net.MAX_URL]u8 = undefined;
            const target = net.navigateTarget(&out, raw[0..@intCast(@max(n, 0))]) catch {
                showHome();
                return 0;
            };
            var zb: [net.MAX_URL + 1]u8 = undefined;
            _ = SetWindowTextA(g_urlbar.?, zMut(&zb, target));
            navigate(target);
            return 0;
        },
        WM_APP_HOME => {
            showHome();
            return 0;
        },
        WM_DESTROY => {
            PostQuitMessage(0);
            return 0;
        },
        else => {},
    }
    return DefWindowProcA(hwnd, msg, wp, lp);
}

fn parseStartUrl() void {
    // 命令行第二个 token 作为起始网址；?test 走内置测试站点
    const cmd = std.mem.span(GetCommandLineA());
    var it = std.mem.tokenizeAny(u8, cmd, " \t");
    _ = it.next(); // 自身路径（可能带引号，够用）
    const arg = it.next() orelse return;
    const t = if (std.mem.eql(u8, arg, "?test")) TEST_SITE else arg;
    const n = @min(t.len, g_start_url.len);
    @memcpy(g_start_url[0..n], t[0..n]);
    g_start_url_len = n;
}

pub fn main() void {
    _ = CoInitializeEx(null, COINIT_APARTMENTTHREADED);
    defer CoUninitialize();

    // 编译期内嵌资源仍在，后续很酷的东西直接取段用
    g_seg_count = assets.load(&g_asset_buf, &g_segs) catch blk: { break :blk 0; };
    if (g_seg_count >= 3) debug("ZBR: embedded assets ready\n");
    parseStartUrl();

    const hInst = GetModuleHandleA(null).?;
    g_dark_brush = CreateSolidBrush(COLOR_BG_DARK);
    g_panel_brush = CreateSolidBrush(COLOR_PANEL);
    const wc = WNDCLASSEXA{
        .cbSize = @sizeOf(WNDCLASSEXA), .style = 0, .lpfnWndProc = &wndProc,
        .cbClsExtra = 0, .cbWndExtra = 0, .hInstance = hInst,
        .hIcon = LoadIconA(hInst, @ptrFromInt(1)),
        .hCursor = LoadCursorA(null, @ptrFromInt(IDC_ARROW)),
        .hbrBackground = g_dark_brush orelse GetStockObject(WHITE_BRUSH),
        .lpszMenuName = null, .lpszClassName = "ZigBrowserWindow",
        .hIconSm = LoadIconA(hInst, @ptrFromInt(1)),
    };
    if (RegisterClassExA(&wc) == 0) return;
    g_main = CreateWindowExA(0, "ZigBrowserWindow", "Zig Browser", WS_OVERLAPPEDWINDOW,
        100, 100, 1080, 720, null, null, hInst, null) orelse return;
    _ = ShowWindow(g_main.?, SW_SHOW);
    _ = UpdateWindow(g_main.?);

    _ = initWebView2();

    var msg: MSG = undefined;
    while (GetMessageA(&msg, null, 0, 0) > 0) {
        _ = TranslateMessage(&msg);
        _ = DispatchMessageA(&msg);
    }
}
