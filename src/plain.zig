//! What a channel may carry: plain data. A value is copied out to every reader, and a ring that writes over
//! its oldest value cannot ask who still reads it, so nothing sent may be something one holder has to end.

/// The declarations that say a type owns something. aegis's owners have the first two, its counted handles the
/// last: a copy of one took no reference.
const owning = [_][]const u8{ "deinit", "moveInto", "release" };

/// Refuses, at compile time, a type that owns something: one that has a declaration of `owning`, itself or in
/// a field, an optional, an array or a union's payload. What a pointer points at is not looked at, as nothing
/// in its type says who frees it.
pub fn require(comptime T: type) void {
    comptime {
        @setEvalBranchQuota(1_000_000);
        if (find(T, "")) |found| {
            const holder = if (found.path.len == 0) "it" else "the field " ++ found.path;
            @compileError("klaxon: " ++ @typeName(T) ++ " cannot be sent: " ++ holder ++ " declares " ++ found.declaration ++ ", so it owns something, and every reader gets a copy. Send what names it, such as an id");
        }
    }
}

const Found = struct {
    /// The fields that lead to the owner, from the type sent; empty for that type itself.
    path: []const u8,
    declaration: []const u8,
};

/// The first owner a value of `T` is or holds.
fn find(comptime T: type, comptime path: []const u8) ?Found {
    switch (@typeInfo(T)) {
        .@"struct", .@"union", .@"enum" => for (owning) |name| {
            if (@hasDecl(T, name)) return .{ .path = path, .declaration = name };
        },
        else => {},
    }
    return switch (@typeInfo(T)) {
        .@"struct" => |info| among(info.field_names, info.field_types, path),
        .@"union" => |info| among(info.field_names, info.field_types, path),
        .optional => |info| find(info.child, path),
        .array => |info| find(info.child, path),
        .error_union => |info| find(info.payload, path),
        else => null,
    };
}

fn among(comptime names: []const [:0]const u8, comptime types: []const type, comptime path: []const u8) ?Found {
    for (names, types) |name, F| {
        if (find(F, if (path.len == 0) name else path ++ "." ++ name)) |found| return found;
    }
    return null;
}
