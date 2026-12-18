//! By convention, root.zig is the root source file when making a package.
const std = @import("std");
const Io = std.Io;
const web = @import("webserver.zig");
const builtin = @import("builtin");

/// Listens for data incoming, parses, formats and writes as a webpage.
/// Does not allocate memory at all, making it faster, but has to guess how much memory it will need.
/// This means it can be wrong, and may return WriteFailed if so.
fn listen_serial_webserver(io: std.Io, reader: *std.Io.Reader, line_buffer: []web.PACKET_TYPE, serverctx: *web.WebserverContext) !void {
    var counter: u32 = 0;

    while (reader.takeDelimiterExclusive('\n')) |line| {
        reader.toss(1);
        // Skip if in invalid form
        if (web.packet.DataPacket.from_slice_legacy(line)) |pkt| {
            line_buffer[counter % line_buffer.len] = pkt;
            var writer: std.Io.Writer = .fixed(serverctx.webpage_buffer);
            const new_size = try web.format_web_page_writer(&writer, line_buffer[0..@min(counter, line_buffer.len)]);
            serverctx.page_length = new_size;
            counter +%= 1;
        } else |err| {
            // Silence the warning, if running in a unit test.
            if (!builtin.is_test) {
                std.log.warn("Skipping packet \"{s}\" due to {s}.", .{ line, @errorName(err) });
            }
        }
        try std.Io.sleep(io, serverctx.poll_interval, .real);
    } else |err| {
        if (err != error.EndOfStream) {
            return err;
        }
    }
}
const FILEWRITER_BUFSIZE: usize = 256;
/// Reads the given data, and uses the writing page formatter to write to a given file.
/// Good for debugging, or for sidestepping the need for an http server in memory constrained scenarios.
/// Assumes that it will recieve data piece by piece, inefficient if all done in one go.
pub fn filewriter_server(io: std.Io, gpa: std.mem.Allocator, reader: *std.Io.Reader, out_path: []const u8) !void {
    // Holds incoming packets.
    var line_buffer: std.ArrayList(web.PACKET_TYPE) = try .initCapacity(gpa, 100);
    defer line_buffer.deinit(gpa);

    var page_buffer: std.ArrayList(u8) = try .initCapacity(gpa, web.template.len + 100);
    defer page_buffer.deinit(gpa);
    {
        var buf: [FILEWRITER_BUFSIZE]u8 = undefined;

        while (reader.takeDelimiterExclusive('\n')) |line| {
            reader.toss(1);
            // Skip if in invalid form
            if (web.packet.DataPacket.from_slice_legacy(line)) |pkt| {
                try line_buffer.append(gpa, pkt);

                var file_handle = try std.Io.Dir.cwd().openFile(io, out_path, .{ .mode = .write_only });
                defer file_handle.close(io);

                var writer_wrapper = file_handle.writer(io, &buf);

                _ = try web.format_web_page_writer(&writer_wrapper.interface, line_buffer.items);
            } else |err| {
                std.log.warn("Skipping packet \"{s}\" due to {s}.", .{ line, @errorName(err) });
            }
        } else |err| {
            if (err != error.EndOfStream) {
                return err;
            }
        }
    }
}

/// Initializes and runs the web server and serial reader & formatter.
/// Allocates resources ONCE, and shares data across separate threads.
pub fn server_start(io: std.Io, gpa: std.mem.Allocator, reader: *std.Io.Reader, port: u16, page_bufsize: u32, line_cap: u32) !void {
    // Holds incoming packets.
    const line_buffer = try gpa.alloc(web.PACKET_TYPE, line_cap);
    defer gpa.free(line_buffer);
    // For our generated page.
    const page_buffer = try gpa.alloc(u8, page_bufsize);
    defer gpa.free(page_buffer);

    // const initial_timestamp = std.Io.Timestamp.now(io, .real).toMilliseconds();

    // prerender webpage so there is not an empty page.
    var writer: std.Io.Writer = .fixed(page_buffer);
    const initial_page_size = try web.format_web_page_writer(&writer, line_buffer);
    std.log.info("Page capacity: {}/{}b, max lines: {}", .{ initial_page_size, page_bufsize, line_cap });
    var wsc: web.WebserverContext = .{ .webpage_buffer = page_buffer, .page_length = initial_page_size, .counter = 0, .poll_interval = .zero };

    var ser_pro: std.Thread = try .spawn(.{}, listen_serial_webserver, .{ io, reader, line_buffer, &wsc });
    defer ser_pro.join();

    try web.start(io, gpa, port, &wsc);
}
// Test stuff
test {
    _ = @import("webserver.zig");
    _ = @import("data_packet.zig");
}

test "reader_fuzzing" {
    try std.testing.fuzz({}, reader_fuzz, .{});
}

/// Emulates a version of the serial_webserver lopp for fuzzing.
/// Generates example inputs via a smith, and then reads them.
fn reader_fuzz(_: void, smith: *std.testing.Smith) !void {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const list_count: u32 = 35;
    const page_size: u32 = 5000;

    // Stores generetd packet string data.
    var generated_inputs: std.ArrayList(u8) = try .initCapacity(gpa, list_count * 15);
    defer generated_inputs.deinit(gpa);

    // Buffer that the smith uses to generate incoherent data.
    var byte_buffer: [64]u8 = undefined;

    // Populate example list:
    for (0..list_count) |idx| {
        switch (idx % 3) {
            0 => {
                smith.bytes(&byte_buffer);
                try generated_inputs.print(gpa, "{s}\n", .{byte_buffer[0..16]});
            },
            else => {
                // try generated_inputs.print(gpa, "[TEMP={d:7.2} C]\n", .{smith.value(f32)});
                try generated_inputs.print(gpa, "[TEMP={d:0<6.2} C]\n", .{smith.value(f32)});
            },
        }
    }

    // Prepare reader for generated data.
    var reader: std.Io.Reader = .fixed(generated_inputs.items);

    var line_buffer: [list_count]web.PACKET_TYPE = undefined;

    // Create a buffer to store the page.
    const page_data = try gpa.alloc(u8, page_size);
    defer gpa.free(page_data);

    var serverctx = web.WebserverContext{ .counter = 0, .page_length = page_size, .poll_interval = .fromSeconds(0), .webpage_buffer = page_data };

    try listen_serial_webserver(io, &reader, &line_buffer, &serverctx);
}
