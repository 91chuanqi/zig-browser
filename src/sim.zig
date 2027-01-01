//! L2 行为状态机仿真：在 Linux host 上跑一串 GUI 事件，打印状态轨迹。
//! 期望轨迹独立写死在 tools/verify.py 里，避免"自己验自己"。
const std = @import("std");
const st = @import("state.zig");
const net = @import("netlogic.zig");

pub fn main() !void {
    var s = st.State{};
    var out: [net.MAX_URL]u8 = undefined;
    const w = std.io.getStdOut().writer();

    const Event = st.Event;
    const events = [_]Event{
        .{ .submit_search = "今天天气" },
        .{ .url_changed = "https://www.baidu.com/s?wd=%E4%BB%8A%E5%A4%A9%E5%A4%A9%E6%B0%94&pn=10" },
        .{ .submit_url = "example.com/a?q=1" },
        .back,
        .forward,
        .escape,
        .{ .submit_url = "   " },
        .back,
        .{ .submit_url = "d.com" },
        .forward,
        .{ .submit_url = "192.168.1.2:8080" },
        .escape,
    };
    for (events, 0..) |ev, i| {
        const action = try s.transition(ev, &out);
        try w.print("{d:0>2}|{s}|{s}|{s}\n", .{
            i,
            @tagName(s.view),
            @tagName(action),
            s.currentUrl(),
        });
    }
}
