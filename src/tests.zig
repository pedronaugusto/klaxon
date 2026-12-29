//! Every test of klaxon, reached from here.
test {
    _ = @import("plain_test.zig");
    _ = @import("broadcast_test.zig");
    _ = @import("latest_test.zig");
    _ = @import("Bell_test.zig");
    _ = @import("testing/orders_test.zig");
    _ = @import("testing/model_test.zig");
}
