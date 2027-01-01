//! 行为状态机：不依赖 Win32、不分配堆内存。
//! GUI 层只负责把 Win32 消息翻译成 Event，再按 Action 做界面动作。
const std = @import("std");
const net = @import("netlogic.zig");

pub const View = enum { home, browsing };
pub const Action = enum { none, navigate, show_home };
pub const HISTORY_MAX = 16;

pub const Event = union(enum) {
    submit_search: []const u8,
    submit_url: []const u8,
    escape,
    url_changed: []const u8,
    back,
    forward,
};

pub const State = struct {
    view: View = .home,
    url: [net.MAX_URL]u8 = undefined,
    url_len: usize = 0,
    history: [HISTORY_MAX][net.MAX_URL]u8 = undefined,
    hist_len: [HISTORY_MAX]usize = undefined,
    hist_count: usize = 0,
    hist_pos: usize = 0,

    pub fn currentUrl(self: *const State) []const u8 {
        return self.url[0..self.url_len];
    }

    fn setCurrent(self: *State, u: []const u8) void {
        const n = @min(u.len, net.MAX_URL);
        @memcpy(self.url[0..n], u[0..n]);
        self.url_len = n;
    }

    fn pushHistory(self: *State, u: []const u8) void {
        // 新导航截断 forward 分支
        self.hist_count = self.hist_pos;
        if (self.hist_count == HISTORY_MAX) {
            var i: usize = 1;
            while (i < HISTORY_MAX) : (i += 1) {
                self.history[i - 1] = self.history[i];
                self.hist_len[i - 1] = self.hist_len[i];
            }
            self.hist_count = HISTORY_MAX - 1;
        }
        const n = @min(u.len, net.MAX_URL);
        @memcpy(self.history[self.hist_count][0..n], u[0..n]);
        self.hist_len[self.hist_count] = n;
        self.hist_count += 1;
        self.hist_pos = self.hist_count;
    }

    /// 返回 GUI 应执行的动作；navigate 时 out 里是待渲染 URL。
    pub fn transition(self: *State, ev: Event, out: []u8) !Action {
        switch (ev) {
            .submit_search => |kw| {
                const u = try net.searchUrl(out, kw);
                self.setCurrent(u);
                self.pushHistory(u);
                self.view = .browsing;
                return .navigate;
            },
            .submit_url => |raw| {
                const u = net.navigateTarget(out, raw) catch |err| switch (err) {
                    error.Empty => {
                        self.view = .home;
                        self.url_len = 0;
                        return .show_home;
                    },
                    error.TooLong => return error.TooLong,
                };
                self.setCurrent(u);
                self.pushHistory(u);
                self.view = .browsing;
                return .navigate;
            },
            .escape => {
                self.view = .home;
                self.url_len = 0;
                return .show_home;
            },
            .url_changed => |actual| {
                // 内核侧同步过来的地址：只更新显示，不重复压历史
                self.setCurrent(actual);
                return .none;
            },
            .back => {
                if (self.hist_pos <= 1) return .none;
                self.hist_pos -= 1;
                const n = self.hist_len[self.hist_pos - 1];
                @memcpy(out[0..n], self.history[self.hist_pos - 1][0..n]);
                self.setCurrent(out[0..n]);
                self.view = .browsing;
                return .navigate;
            },
            .forward => {
                if (self.hist_pos >= self.hist_count) return .none;
                self.hist_pos += 1;
                const n = self.hist_len[self.hist_pos - 1];
                @memcpy(out[0..n], self.history[self.hist_pos - 1][0..n]);
                self.setCurrent(out[0..n]);
                self.view = .browsing;
                return .navigate;
            },
        }
    }
};

// ---------------- L1 单测 / L2 仿真的基础断言 ----------------
test "state: 初始为首页、无历史" {
    var s = State{};
    try std.testing.expectEqual(View.home, s.view);
    try std.testing.expectEqualStrings("", s.currentUrl());
    try std.testing.expectEqual(@as(usize, 0), s.hist_count);
}

test "state: 搜索→浏览→Esc→回首页，历史保留" {
    var s = State{};
    var out: [net.MAX_URL]u8 = undefined;
    try std.testing.expectEqual(Action.navigate, try s.transition(.{ .submit_search = "你好" }, &out));
    try std.testing.expectEqual(View.browsing, s.view);
    try std.testing.expectEqualStrings("https://www.baidu.com/s?wd=%E4%BD%A0%E5%A5%BD", out[0..s.url_len]);
    try std.testing.expectEqual(Action.show_home, try s.transition(.escape, &out));
    try std.testing.expectEqual(View.home, s.view);
    try std.testing.expectEqual(@as(usize, 1), s.hist_count);
}

test "state: 地址栏空输入回首页，网址输入补协议" {
    var s = State{};
    var out: [net.MAX_URL]u8 = undefined;
    try std.testing.expectEqual(Action.show_home, try s.transition(.{ .submit_url = "  " }, &out));
    try std.testing.expectEqual(Action.navigate, try s.transition(.{ .submit_url = "baidu.com" }, &out));
    try std.testing.expectEqualStrings("https://baidu.com", s.currentUrl());
}

test "state: back/forward 与截断 forward 分支" {
    var s = State{};
    var out: [net.MAX_URL]u8 = undefined;
    _ = try s.transition(.{ .submit_url = "a.com" }, &out);
    _ = try s.transition(.{ .submit_url = "b.com" }, &out);
    _ = try s.transition(.{ .submit_url = "c.com" }, &out);
    try std.testing.expectEqual(Action.navigate, try s.transition(.back, &out));
    try std.testing.expectEqualStrings("https://b.com", s.currentUrl());
    _ = try s.transition(.back, &out);
    try std.testing.expectEqual(Action.none, try s.transition(.back, &out));
    try std.testing.expectEqual(Action.navigate, try s.transition(.forward, &out));
    try std.testing.expectEqualStrings("https://b.com", s.currentUrl());
    // 在中间位置发起新导航，forward 分支应被截断
    _ = try s.transition(.{ .submit_url = "d.com" }, &out);
    try std.testing.expectEqual(@as(usize, 3), s.hist_count);
    try std.testing.expectEqual(Action.none, try s.transition(.forward, &out));
}

test "state: url_changed 只同步显示不压历史" {
    var s = State{};
    var out: [net.MAX_URL]u8 = undefined;
    _ = try s.transition(.{ .submit_url = "a.com" }, &out);
    try std.testing.expectEqual(Action.none, try s.transition(.{ .url_changed = "https://a.com/next" }, &out));
    try std.testing.expectEqualStrings("https://a.com/next", s.currentUrl());
    try std.testing.expectEqual(@as(usize, 1), s.hist_count);
}

test "state: 历史容量上限不越界" {
    var s = State{};
    var out: [net.MAX_URL]u8 = undefined;
    var i: usize = 0;
    while (i < HISTORY_MAX + 5) : (i += 1) {
        var tmp: [32]u8 = undefined;
        const u = try std.fmt.bufPrint(&tmp, "h{d}.com", .{i});
        _ = try s.transition(.{ .submit_url = u }, &out);
    }
    try std.testing.expectEqual(@as(usize, HISTORY_MAX), s.hist_count);
    try std.testing.expectEqual(View.browsing, s.view);
}
