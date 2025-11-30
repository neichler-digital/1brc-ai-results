const std = @import("std");

const Station = struct {
    min: f64,
    max: f64,
    sum: f64,
    count: u64,

    fn init(temp: f64) Station {
        return .{
            .min = temp,
            .max = temp,
            .sum = temp,
            .count = 1,
        };
    }

    fn update(self: *Station, temp: f64) void {
        self.min = @min(self.min, temp);
        self.max = @max(self.max, temp);
        self.sum += temp;
        self.count += 1;
    }

    fn mean(self: Station) f64 {
        return self.sum / @as(f64, @floatFromInt(self.count));
    }
};

fn roundToOneDecimal(value: f64) f64 {
    return @round(value * 10.0) / 10.0;
}

fn formatTemp(temp: f64) [8]u8 {
    var buf: [8]u8 = undefined;
    const rounded = roundToOneDecimal(temp);
    _ = std.fmt.bufPrint(&buf, "{d:.1}", .{rounded}) catch unreachable;
    return buf;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);

    if (args.len < 2) {
        std.debug.print("Usage: {s} <input_file>\n", .{args[0]});
        return;
    }

    const file = try std.fs.cwd().openFile(args[1], .{});
    defer file.close();

    var stations = std.StringHashMap(Station).init(allocator);
    defer {
        var it = stations.iterator();
        while (it.next()) |entry| {
            allocator.free(entry.key_ptr.*);
        }
        stations.deinit();
    }

    var buf_reader = std.io.bufferedReader(file.reader());
    var reader = buf_reader.reader();

    var line_buf: [256]u8 = undefined;
    while (reader.readUntilDelimiterOrEof(&line_buf, '\n')) |maybe_line| {
        const line = maybe_line orelse break;
        if (line.len == 0) continue;

        // Find the semicolon separator
        const sep_idx = std.mem.lastIndexOfScalar(u8, line, ';') orelse continue;
        const name = line[0..sep_idx];
        const temp_str = line[sep_idx + 1 ..];

        const temp = std.fmt.parseFloat(f64, temp_str) catch continue;

        if (stations.getPtr(name)) |station| {
            station.update(temp);
        } else {
            const name_copy = try allocator.dupe(u8, name);
            try stations.put(name_copy, Station.init(temp));
        }
    } else |err| {
        return err;
    }

    // Collect and sort station names
    var names = std.ArrayList([]const u8).init(allocator);
    defer names.deinit();

    var it = stations.keyIterator();
    while (it.next()) |key| {
        try names.append(key.*);
    }

    std.mem.sort([]const u8, names.items, {}, struct {
        fn lessThan(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lessThan);

    // Output results
    const stdout = std.io.getStdOut().writer();
    try stdout.writeAll("{");

    for (names.items, 0..) |name, i| {
        if (i > 0) try stdout.writeAll(", ");

        const station = stations.get(name).?;
        try stdout.print("{s}={d:.1}/{d:.1}/{d:.1}", .{
            name,
            roundToOneDecimal(station.min),
            roundToOneDecimal(station.mean()),
            roundToOneDecimal(station.max),
        });
    }

    try stdout.writeAll("}\n");
}
