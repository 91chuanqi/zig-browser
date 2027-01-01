//! 纯逻辑层：不依赖 Win32、不分配堆内存，可在 Linux host 上直接 zig test。
//! 负责把输入变成"要打开的 URL"，以及百度搜索词的百分号编码。
const std = @import("std");

pub const BAIDU = "https://www.baidu.com/s?wd=";
pub const MAX_URL = 1024;

pub const TargetError = error{ TooLong, Empty };

fn isUnreserved(c: u8) bool {
    return (c >= 'A' and c <= 'Z') or (c >= 'a' and c <= 'z') or
        (c >= '0' and c <= '9') or c == '-' or c == '_' or c == '.' or c == '~';
}

fn hexUpper(n: u8) u8 {
    return if (n < 10) '0' + n else 'A' + (n - 10);
}

/// 把任意 UTF-8 字节按字节做 %XX 编码（大写 hex），等价于 Python quote(s, safe="")。
pub fn percentEncode(out: []u8, input: []const u8) ![]const u8 {
    var n: usize = 0;
    for (input) |c| {
        const need: usize = if (isUnreserved(c)) 1 else 3;
        if (n + need > out.len) return TargetError.TooLong;
        if (isUnreserved(c)) {
            out[n] = c;
            n += 1;
        } else {
            out[n] = '%';
            out[n + 1] = hexUpper(c >> 4);
            out[n + 2] = hexUpper(c & 0x0f);
            n += 3;
        }
    }
    return out[0..n];
}

pub fn searchUrl(out: []u8, keyword: []const u8) ![]const u8 {
    if (BAIDU.len > out.len) return TargetError.TooLong;
    @memcpy(out[0..BAIDU.len], BAIDU);
    const tail = try percentEncode(out[BAIDU.len..], std.mem.trim(u8, keyword, " \t\r\n"));
    return out[0 .. BAIDU.len + tail.len];
}

fn startsWithAny(t: []const u8, prefixes: []const []const u8) bool {
    for (prefixes) |p| {
        if (t.len >= p.len and std.ascii.eqlIgnoreCase(t[0..p.len], p)) return true;
    }
    return false;
}

fn isIpv4ish(s: []const u8) bool {
    var parts: usize = 0;
    var it = std.mem.splitScalar(u8, s, '.');
    while (it.next()) |p| {
        if (p.len == 0 or p.len > 3) return false;
        for (p) |c| if (c < '0' or c > '9') return false;
        parts += 1;
    }
    return parts == 4;
}

/// 近似 DOMAINISH：localhost / IPv4 / 含点且无空白斜杠的域名（可带端口与路径）。
fn looksLikeDomain(t: []const u8) bool {
    if (t.len == 0) return false;
    for (t) |c| if (c == ' ' or c == '\t' or c == '\r' or c == '\n') return false;

    const slash = std.mem.indexOfScalar(u8, t, '/') orelse t.len;
    const head = t[0..slash];
    if (head.len == 0) return false;

    // 去掉 :port
    const colon = std.mem.indexOfScalar(u8, head, ':') orelse head.len;
    const host = head[0..colon];
    if (colon < head.len) {
        for (head[colon + 1 ..]) |c| if (c < '0' or c > '9') return false;
    }
    if (std.ascii.eqlIgnoreCase(host, "localhost")) return true;
    if (isIpv4ish(host)) return true;
    if (std.mem.indexOfScalar(u8, host, '.') == null) return false;
    // 域名部分只允许 ASCII 常见字符，中文等直接当搜索词
    for (host) |c| {
        if (c > 0x7f) return false;
        if (!(std.ascii.isAlphanumeric(c) or c == '-' or c == '.' or c == '_')) return false;
    }
    return true;
}

/// 地址栏输入 → URL。空输入返回 error.Empty；不像网址的当搜索词走百度。
pub fn navigateTarget(out: []u8, raw: []const u8) ![]const u8 {
    const t = std.mem.trim(u8, raw, " \t\r\n");
    if (t.len == 0) return TargetError.Empty;
    if (startsWithAny(t, &.{ "http://", "https://", "file://", "about:" })) {
        if (t.len > out.len) return TargetError.TooLong;
        @memcpy(out[0..t.len], t);
        return out[0..t.len];
    }
    if (looksLikeDomain(t)) {
        const prefix = "https://";
        if (prefix.len + t.len > out.len) return TargetError.TooLong;
        @memcpy(out[0..prefix.len], prefix);
        @memcpy(out[prefix.len .. prefix.len + t.len], t);
        return out[0 .. prefix.len + t.len];
    }
    return searchUrl(out, t);
}

// ---------------- L1 纯逻辑单测 ----------------
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;

test "percentEncode: unreserved 原样，中文按 UTF-8 字节大写 hex" {
    var buf: [256]u8 = undefined;
    try expectEqualStrings("abc-X_1.2~", try percentEncode(&buf, "abc-X_1.2~"));
    try expectEqualStrings("%E4%BB%8A%E5%A4%A9%E5%A4%A9%E6%B0%94", try percentEncode(&buf, "今天天气"));
    try expectEqualStrings("A%20B%2FC%3F", try percentEncode(&buf, "A B/C?"));
}

test "searchUrl: 百度前缀 + 编码 + 两端空白裁剪" {
    var buf: [MAX_URL]u8 = undefined;
    try expectEqualStrings(
        "https://www.baidu.com/s?wd=%E4%BD%A0%E5%A5%BD",
        try searchUrl(&buf, "  你好  "),
    );
}

test "navigateTarget: 域名补 https，搜索词走百度，协议原样" {
    var buf: [MAX_URL]u8 = undefined;
    try expectEqualStrings("https://baidu.com", try navigateTarget(&buf, "baidu.com"));
    try expectEqualStrings("https://example.com/a?q=1", try navigateTarget(&buf, "example.com/a?q=1"));
    try expectEqualStrings("https://192.168.1.2:8080", try navigateTarget(&buf, "192.168.1.2:8080"));
    try expectEqualStrings("https://localhost:8080", try navigateTarget(&buf, "localhost:8080"));
    try expectEqualStrings("https://example.com", try navigateTarget(&buf, "https://example.com"));
    try expectEqualStrings("about:blank", try navigateTarget(&buf, "about:blank"));
    try expectEqualStrings(
        "https://www.baidu.com/s?wd=%E4%BB%8A%E5%A4%A9%E5%A4%A9%E6%B0%94",
        try navigateTarget(&buf, "今天天气"),
    );
    try expectError(TargetError.Empty, navigateTarget(&buf, "   "));
}

test "navigateTarget: 缓冲区边界不越界" {
    var small: [8]u8 = undefined;
    try expectError(TargetError.TooLong, navigateTarget(&small, "baidu.com/a"));
    try expectError(TargetError.TooLong, percentEncode(&small, "今天天气"));
}
