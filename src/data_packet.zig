const std = @import("std");

///Used for finding indexes of fields at compile time.
fn range_finder(comptime T: type, slice: []const T, tokens: [2]T, offset: usize) ?[2]usize {
    const first = std.mem.findScalarPos(T, slice, offset, tokens[0]) orelse return null;
    const last = std.mem.findScalarPos(T, slice, first, tokens[1]) orelse return null;
    return [2]usize{ first, last };
}

/// Datapacket type. Lines are read and parsed into this datatype.
pub const DataPacket = struct {
    temperature: f32,
    order: ?u32,

    const Self = @This();

    const PacketParseError = error{InputTooSmall};

    /// Old constructor for [TEMP=000.00 C] format.
    pub fn from_slice_legacy(input_slice: []const u8) (std.fmt.ParseFloatError || PacketParseError)!Self {
        const example_schema = "[TEMP=000.00 C]";
        const field_1 = comptime range_finder(u8, example_schema, .{ '0', ' ' }, 0) orelse @compileError("Could not find indexes for field 1");

        if (input_slice.len < field_1[1]) return PacketParseError.InputTooSmall;
        const temp = try std.fmt.parseFloat(@FieldType(Self, "temperature"), input_slice[field_1[0]..field_1[1]]);
        return Self{ .temperature = temp, .order = null };
    }

    pub fn from_slice(input_slice: []const u8) (std.fmt.ParseIntError || PacketParseError)!Self {
        if (input_slice.len < 3) return PacketParseError.InputTooSmall;
        const raw = try std.fmt.parseInt(u32, input_slice[2..], 16);
        const temp = @as(@FieldType(Self, "temperature"), @floatFromInt(raw)) * 0.000_01;
        return Self{ .temperature = temp, .order = null };
    }
};

test "Hexpacket Construct" {
    const input_slices = [_]*const [9:0]u8{"0x020c66c"};
    const matching = [_]f32{21.47948};

    for (input_slices, 0..) |slice, idx| {
        const packet: DataPacket = try .from_slice(slice);
        try std.testing.expectApproxEqAbs(packet.temperature, matching[idx], 0.11);
    }
}

test "DataPacket Construct Legacy Good" {
    const input_slices = [_]*const [15:0]u8{ "[TEMP=017.17 C]", "[TEMP=167.00 C]", "[TEMP=018.12 C]", "[TEMP=-01.00 C]" };
    const matching = [_]f32{ 17.17, 167.0, 18.12, -1.0 };

    for (input_slices, 0..) |slice, idx| {
        const packet: DataPacket = try .from_slice_legacy(slice);
        try std.testing.expectApproxEqAbs(packet.temperature, matching[idx], 0.11);
    }
}
test "DataPacket Construct Legacy TooSmall" {
    const uniontype = (std.fmt.ParseIntError || DataPacket.PacketParseError)!DataPacket;
    const data = [_]uniontype{ DataPacket.from_slice_legacy("[TEMP=0]"), DataPacket.from_slice_legacy(""), DataPacket.from_slice_legacy("[TEMP=000.0") };

    for (data) |res| {
        try std.testing.expectError(DataPacket.PacketParseError.InputTooSmall, res);
    }
}
test "DataPacket Construct Legacy InvalidCharacter" {
    const InvalidChar = std.fmt.ParseIntError.InvalidCharacter;
    try std.testing.expectError(InvalidChar, DataPacket.from_slice_legacy("[TEMP=AAA.AA]"));
    try std.testing.expectError(InvalidChar, DataPacket.from_slice_legacy("[TEMP=000.0]"));
}

fn fuzz_datapacket_ser(_: void, smith: *std.testing.Smith) !void {
    var buffer: [32]u8 = undefined;
    smith.bytes(&buffer);
    _ = DataPacket.from_slice_legacy(&buffer) catch |err| {
        switch (err) {
            std.fmt.ParseFloatError.InvalidCharacter, DataPacket.PacketParseError.InputTooSmall => {},
            // else => {
            //     return err;
            // },
        }
    };
}

test "fuzzing" {
    try std.testing.fuzz({}, fuzz_datapacket_ser, .{});
}
