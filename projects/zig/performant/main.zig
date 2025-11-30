const std = @import("std");
const Allocator = std.mem.Allocator;

// High-performance 1BRC solution using:
// - Memory-mapped I/O
// - Multi-threading
// - Custom hash map with open addressing
// - Minimal allocations

const StationStats = struct {
    min: i32 = std.math.maxInt(i32),
    max: i32 = std.math.minInt(i32),
    sum: i64 = 0,
    count: u64 = 0,
    name: []const u8 = &.{},

    fn update(self: *StationStats, temp: i32) void {
        self.min = @min(self.min, temp);
        self.max = @max(self.max, temp);
        self.sum += temp;
        self.count += 1;
    }

    fn merge(self: *StationStats, other: *const StationStats) void {
        self.min = @min(self.min, other.min);
        self.max = @max(self.max, other.max);
        self.sum += other.sum;
        self.count += other.count;
    }
};

// Custom hash map with open addressing for better cache performance
const HASH_MAP_SIZE: usize = 16384; // Power of 2, should be >> number of unique stations

const HashEntry = struct {
    hash: u64 = 0,
    stats: StationStats = .{},
    occupied: bool = false,
};

const StationHashMap = struct {
    entries: []HashEntry,
    allocator: Allocator,

    fn init(allocator: Allocator) !StationHashMap {
        const entries = try allocator.alloc(HashEntry, HASH_MAP_SIZE);
        @memset(entries, HashEntry{});
        return .{
            .entries = entries,
            .allocator = allocator,
        };
    }

    fn deinit(self: *StationHashMap) void {
        self.allocator.free(self.entries);
    }

    inline fn hash(name: []const u8) u64 {
        // FNV-1a hash
        var h: u64 = 0xcbf29ce484222325;
        for (name) |byte| {
            h ^= byte;
            h *%= 0x100000001b3;
        }
        return h;
    }

    fn getOrCreate(self: *StationHashMap, name: []const u8) *StationStats {
        const h = hash(name);
        var idx = h & (HASH_MAP_SIZE - 1);

        while (true) {
            const entry = &self.entries[idx];
            if (!entry.occupied) {
                entry.hash = h;
                entry.stats.name = name;
                entry.occupied = true;
                return &entry.stats;
            }
            if (entry.hash == h and std.mem.eql(u8, entry.stats.name, name)) {
                return &entry.stats;
            }
            idx = (idx + 1) & (HASH_MAP_SIZE - 1);
        }
    }

    fn getAllOccupied(self: *const StationHashMap, allocator: Allocator) ![]*StationStats {
        var count: usize = 0;
        for (self.entries) |*entry| {
            if (entry.occupied) count += 1;
        }

        const result = try allocator.alloc(*StationStats, count);
        var i: usize = 0;
        for (self.entries) |*entry| {
            if (entry.occupied) {
                result[i] = &entry.stats;
                i += 1;
            }
        }
        return result;
    }
};

// Parse temperature from string like "-12.3" or "45.6"
// Returns temperature * 10 as integer (e.g., -123 or 456)
inline fn parseTemperature(s: []const u8) i32 {
    var idx: usize = 0;
    var negative = false;

    if (s[0] == '-') {
        negative = true;
        idx = 1;
    }

    // Parse integer part
    var result: i32 = 0;
    while (idx < s.len and s[idx] != '.') {
        result = result * 10 + @as(i32, s[idx] - '0');
        idx += 1;
    }

    // Skip decimal point
    idx += 1;

    // Parse fractional part (always 1 digit)
    if (idx < s.len) {
        result = result * 10 + @as(i32, s[idx] - '0');
    }

    return if (negative) -result else result;
}

fn processChunk(data: []const u8, map: *StationHashMap) void {
    var pos: usize = 0;

    while (pos < data.len) {
        // Find semicolon
        var semi_pos = pos;
        while (semi_pos < data.len and data[semi_pos] != ';') {
            semi_pos += 1;
        }

        if (semi_pos >= data.len) break;

        const name = data[pos..semi_pos];

        // Find newline
        var end_pos = semi_pos + 1;
        while (end_pos < data.len and data[end_pos] != '\n') {
            end_pos += 1;
        }

        const temp_str = data[semi_pos + 1 .. end_pos];
        const temp = parseTemperature(temp_str);

        const stats = map.getOrCreate(name);
        stats.update(temp);

        pos = end_pos + 1;
    }
}

const WorkerContext = struct {
    data: []const u8,
    map: *StationHashMap,
};

fn workerThread(ctx: WorkerContext) void {
    processChunk(ctx.data, ctx.map);
}

fn mergeResults(allocator: Allocator, maps: []StationHashMap) !std.StringHashMap(StationStats) {
    var result = std.StringHashMap(StationStats).init(allocator);

    for (maps) |*map| {
        for (map.entries) |*entry| {
            if (entry.occupied) {
                const gop = try result.getOrPut(entry.stats.name);
                if (gop.found_existing) {
                    gop.value_ptr.merge(&entry.stats);
                } else {
                    gop.value_ptr.* = entry.stats;
                }
            }
        }
    }

    return result;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);

    const file_path = if (args.len > 1) args[1] else "sample.txt";

    // Memory-map the file
    const file = try std.fs.cwd().openFile(file_path, .{});
    defer file.close();

    const file_size = try file.getEndPos();
    const data = try std.posix.mmap(
        null,
        file_size,
        std.posix.PROT.READ,
        .{ .TYPE = .PRIVATE },
        file.handle,
        0,
    );
    defer std.posix.munmap(data);

    // Determine number of threads
    const num_threads = std.Thread.getCpuCount() catch 4;

    // Create per-thread hash maps
    var thread_maps = try allocator.alloc(StationHashMap, num_threads);
    defer allocator.free(thread_maps);
    for (thread_maps) |*map| {
        map.* = try StationHashMap.init(allocator);
    }
    defer for (thread_maps) |*map| {
        map.deinit();
    };

    // Calculate chunk boundaries (align to newlines)
    const chunk_size = file_size / num_threads;
    var chunk_starts = try allocator.alloc(usize, num_threads);
    defer allocator.free(chunk_starts);
    var chunk_ends = try allocator.alloc(usize, num_threads);
    defer allocator.free(chunk_ends);

    chunk_starts[0] = 0;
    for (1..num_threads) |i| {
        var pos = i * chunk_size;
        // Find next newline
        while (pos < file_size and data[pos] != '\n') {
            pos += 1;
        }
        pos += 1; // Skip the newline
        chunk_starts[i] = pos;
        chunk_ends[i - 1] = pos;
    }
    chunk_ends[num_threads - 1] = file_size;

    // Spawn worker threads
    var threads = try allocator.alloc(std.Thread, num_threads);
    defer allocator.free(threads);

    for (0..num_threads) |i| {
        const start = chunk_starts[i];
        const end = chunk_ends[i];
        threads[i] = try std.Thread.spawn(.{}, workerThread, .{WorkerContext{
            .data = data[start..end],
            .map = &thread_maps[i],
        }});
    }

    // Wait for all threads
    for (threads) |thread| {
        thread.join();
    }

    // Merge results
    var merged = try mergeResults(allocator, thread_maps);
    defer merged.deinit();

    // Sort by station name
    var stations = try allocator.alloc([]const u8, merged.count());
    defer allocator.free(stations);

    var iter = merged.keyIterator();
    var i: usize = 0;
    while (iter.next()) |key| {
        stations[i] = key.*;
        i += 1;
    }

    std.mem.sort([]const u8, stations, {}, struct {
        fn lessThan(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lessThan);

    // Output results
    const stdout = std.io.getStdOut().writer();
    try stdout.writeAll("{");

    for (stations, 0..) |name, idx| {
        const stats = merged.get(name).?;
        // Round to nearest: add 5 (or -5) then truncate
        const sum_for_round = if (stats.sum >= 0)
            stats.sum + @as(i64, @intCast(stats.count / 2))
        else
            stats.sum - @as(i64, @intCast(stats.count / 2));
        const mean: i32 = @intCast(@divTrunc(sum_for_round, @as(i64, @intCast(stats.count))));

        if (idx > 0) try stdout.writeAll(", ");
        try stdout.print("{s}=", .{name});
        try formatTemp(stdout, stats.min);
        try stdout.writeAll("/");
        try formatTemp(stdout, mean);
        try stdout.writeAll("/");
        try formatTemp(stdout, stats.max);
    }

    try stdout.writeAll("}\n");
}

fn formatTemp(writer: anytype, temp: i32) !void {
    if (temp < 0) {
        try writer.writeAll("-");
        const abs_temp: u32 = @intCast(-temp);
        try writer.print("{d}.{d}", .{ abs_temp / 10, abs_temp % 10 });
    } else {
        const u_temp: u32 = @intCast(temp);
        try writer.print("{d}.{d}", .{ u_temp / 10, u_temp % 10 });
    }
}
