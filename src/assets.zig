//! 编译期内嵌资源：home.zlib 由 tools/make_assets.py 生成，经 @embedFile 编进 .rdata。
//! 运行时用 std.compress.zlib 自解压，再按 ZBR1 容器解析出文本/图片/音频段。
//! 本模块不依赖 Win32，可在 host 上直接 zig test。
const std = @import("std");

pub const compressed = @embedFile("home.zlib");
pub const MAGIC = "ZBR1";
pub const MAX_SEGMENTS = 8;
pub const MAX_DECOMPRESSED = 16 * 1024;

pub const AssetError = error{
    BadMagic,
    TooManySegments,
    Truncated,
    BadKind,
    BufferTooSmall,
    BadZlib,
};

pub const Segment = struct {
    kind: u8,
    data: []const u8,
};

fn readU32(b: []const u8) u32 {
    return std.mem.readInt(u32, b[0..4], .little);
}

/// 运行时自解压：返回写进 out 的容器切片。
pub fn decompress(out: []u8) ![]const u8 {
    var fbs = std.io.fixedBufferStream(compressed);
    var dec = std.compress.zlib.decompressor(fbs.reader());
    const n = dec.reader().readAll(out) catch return AssetError.BadZlib;
    return out[0..n];
}

/// 解析 ZBR1 容器，严格校验边界，不做任何分配。
pub fn parse(container: []const u8, segs: *[MAX_SEGMENTS]Segment) !usize {
    if (container.len < 8 or !std.mem.eql(u8, container[0..4], MAGIC)) return AssetError.BadMagic;
    const count = readU32(container[4..8]);
    if (count > MAX_SEGMENTS) return AssetError.TooManySegments;
    var off: usize = 8;
    var i: usize = 0;
    while (i < count) : (i += 1) {
        if (off + 5 > container.len) return AssetError.Truncated;
        const kind = container[off];
        if (kind != 'T' and kind != 'I' and kind != 'A') return AssetError.BadKind;
        const len = readU32(container[off + 1 .. off + 5]);
        off += 5;
        if (off + len > container.len) return AssetError.Truncated;
        segs[i] = .{ .kind = kind, .data = container[off .. off + len] };
        off += len;
    }
    return count;
}

/// 一步到位：自解压 + 解析。GUI 启动时调用，后续很酷的东西直接取段用。
pub fn load(buf: []u8, segs: *[MAX_SEGMENTS]Segment) !usize {
    if (buf.len < MAX_DECOMPRESSED) return AssetError.BufferTooSmall;
    const container = try decompress(buf);
    return parse(container, segs);
}

pub fn find(segs: []const Segment, count: usize, kind: u8) ?[]const u8 {
    for (segs[0..count]) |s| if (s.kind == kind) return s.data;
    return null;
}

// ---------------- L1 单测：自解压与容器解析 ----------------
test "assets: 运行时自解压还原 ZBR1 容器" {
    var buf: [MAX_DECOMPRESSED]u8 = undefined;
    const c = try decompress(&buf);
    try std.testing.expectEqual(@as(usize, 4758), c.len);
    try std.testing.expectEqualStrings(MAGIC, c[0..4]);
}

test "assets: 三段荷载（文本/图片/音频）边界与签名" {
    var buf: [MAX_DECOMPRESSED]u8 = undefined;
    var segs: [MAX_SEGMENTS]Segment = undefined;
    const n = try load(&buf, &segs);
    try std.testing.expectEqual(@as(usize, 3), n);
    try std.testing.expectEqual(@as(u8, 'T'), segs[0].kind);
    try std.testing.expectEqual(@as(u8, 'I'), segs[1].kind);
    try std.testing.expectEqual(@as(u8, 'A'), segs[2].kind);
    try std.testing.expectEqual(@as(usize, 141), segs[0].data.len);
    try std.testing.expectEqual(@as(usize, 4150), segs[1].data.len);
    try std.testing.expectEqual(@as(usize, 444), segs[2].data.len);
    try std.testing.expectEqualStrings("BM", find(&segs, n, 'I').?[0..2]);
    try std.testing.expectEqualStrings("RIFF", find(&segs, n, 'A').?[0..4]);
    try std.testing.expect(std.mem.indexOf(u8, find(&segs, n, 'T').?, "www.baidu.com") != null);
}

test "assets: 损坏数据被拒绝而非越界" {
    var segs: [MAX_SEGMENTS]Segment = undefined;
    try std.testing.expectError(AssetError.BadMagic, parse("NOPE\x01\x00\x00\x00", &segs));
    try std.testing.expectError(AssetError.Truncated, parse("ZBR1\x01\x00\x00\x00T\xff\x00\x00\x00", &segs));
    try std.testing.expectError(AssetError.BadKind, parse("ZBR1\x01\x00\x00\x00X\x01\x00\x00\x00a", &segs));
    try std.testing.expectError(AssetError.TooManySegments, parse("ZBR1\xff\x00\x00\x00", &segs));
}
