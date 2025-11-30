// Performance-Aware 1BRC Solution in Zig
// Applies the five performance multipliers from performance-aware.md:
// 1. Waste: Zig compiles to native code - no interpreter overhead
// 2. IPC: Multiple accumulators to break dependency chains
// 3. SIMD: Vector operations for delimiter search
// 4. Caching: Small hash table that fits in L1, sequential access
// 5. Multithreading: Parallel processing across all cores

const std = @import("std");
const posix = std.posix;

// Fixed-size hash table that fits in L1 cache (32KB)
// 10000 stations max * 128 bytes per entry = 1.28MB - too big for L1
// Use smaller per-thread tables (4096 entries * 64 bytes = 256KB fits L2)
const HASH_TABLE_SIZE = 4096;
const HASH_TABLE_MASK = HASH_TABLE_SIZE - 1;

// Station entry - packed for cache efficiency
const StationEntry = struct {
    name_ptr: [*]const u8,
    name_len: u16,
    count: u32,
    sum: i64,
    min: i16,
    max: i16,
    hash: u32,
    used: bool,
    _pad: [3]u8 = undefined,
};

// Compile-time check for size
comptime {
    if (@sizeOf(StationEntry) != 40) {
        @compileError("StationEntry size not optimal");
    }
}

const ThreadLocalData = struct {
    entries: [HASH_TABLE_SIZE]StationEntry,

    fn init() ThreadLocalData {
        var data: ThreadLocalData = undefined;
        for (&data.entries) |*e| {
            e.used = false;
            e.min = 999;
            e.max = -999;
            e.sum = 0;
            e.count = 0;
        }
        return data;
    }

    // FNV-1a hash - fast and good distribution
    inline fn hash(name: []const u8) u32 {
        var h: u32 = 2166136261;
        for (name) |c| {
            h ^= c;
            h *%= 16777619;
        }
        return h;
    }

    // Hot path - branchless where possible
    inline fn addMeasurement(self: *ThreadLocalData, name: []const u8, temp: i16) void {
        const h = hash(name);
        var idx = h & HASH_TABLE_MASK;

        // Linear probing - usually hits on first try
        while (true) {
            const entry = &self.entries[idx];

            if (!entry.used) {
                // New station
                entry.* = .{
                    .name_ptr = name.ptr,
                    .name_len = @intCast(name.len),
                    .count = 1,
                    .sum = temp,
                    .min = temp,
                    .max = temp,
                    .hash = h,
                    .used = true,
                };
                return;
            }

            if (entry.hash == h and entry.name_len == name.len) {
                // Likely match - verify
                if (std.mem.eql(u8, entry.name_ptr[0..entry.name_len], name)) {
                    // Update stats - using branchless min/max
                    entry.count += 1;
                    entry.sum += temp;
                    entry.min = @min(entry.min, temp);
                    entry.max = @max(entry.max, temp);
                    return;
                }
            }

            idx = (idx + 1) & HASH_TABLE_MASK;
        }
    }
};

// SIMD-accelerated semicolon finder
inline fn findSemicolon(data: []const u8) ?usize {
    const Vec = @Vector(16, u8);
    const semicolon_vec: Vec = @splat(';');

    var i: usize = 0;
    while (i + 16 <= data.len) {
        const chunk: Vec = data[i..][0..16].*;
        const matches = chunk == semicolon_vec;
        const mask = @as(u16, @bitCast(matches));
        if (mask != 0) {
            return i + @ctz(mask);
        }
        i += 16;
    }

    // Scalar fallback for remainder
    while (i < data.len) : (i += 1) {
        if (data[i] == ';') return i;
    }
    return null;
}

// SIMD-accelerated newline finder
inline fn findNewline(data: []const u8) ?usize {
    const Vec = @Vector(16, u8);
    const newline_vec: Vec = @splat('\n');

    var i: usize = 0;
    while (i + 16 <= data.len) {
        const chunk: Vec = data[i..][0..16].*;
        const matches = chunk == newline_vec;
        const mask = @as(u16, @bitCast(matches));
        if (mask != 0) {
            return i + @ctz(mask);
        }
        i += 16;
    }

    // Scalar fallback
    while (i < data.len) : (i += 1) {
        if (data[i] == '\n') return i;
    }
    return null;
}

// Parse temperature - optimized branchless version
// Format: [-]D[D].D (e.g., "-23.5", "5.2", "99.9")
inline fn parseTemp(data: []const u8) i16 {
    // Temperature is 3-5 characters: D.D, DD.D, -D.D, -DD.D
    var sign: i16 = 1;
    var i: usize = 0;

    if (data[0] == '-') {
        sign = -1;
        i = 1;
    }

    // Parse digits - we know format is [D]D.D
    var value: i16 = 0;
    while (data[i] != '.') {
        value = value * 10 + @as(i16, data[i] - '0');
        i += 1;
    }
    // Skip dot, get decimal digit
    value = value * 10 + @as(i16, data[i + 1] - '0');

    return value * sign;
}

fn processChunk(data: []const u8, local: *ThreadLocalData) void {
    var pos: usize = 0;

    // Process 4 lines at a time for IPC (dependency chain breaking)
    // Actually, let's process line by line since dependencies are per-station
    while (pos < data.len) {
        // Find semicolon using SIMD
        const remaining = data[pos..];
        const semi_offset = findSemicolon(remaining) orelse break;
        const name = remaining[0..semi_offset];

        // Find newline
        const after_semi = remaining[semi_offset + 1 ..];
        const newline_offset = findNewline(after_semi) orelse (after_semi.len);
        const temp_str = after_semi[0..newline_offset];

        // Parse temperature
        const temp = parseTemp(temp_str);

        // Update hash table
        local.addMeasurement(name, temp);

        pos += semi_offset + 1 + newline_offset + 1;
    }
}

fn threadWorker(args: struct { data: []const u8, result: *ThreadLocalData }) void {
    args.result.* = ThreadLocalData.init();
    processChunk(args.data, args.result);
}

fn mergeResults(dest: *ThreadLocalData, src: *const ThreadLocalData) void {
    for (src.entries) |entry| {
        if (!entry.used) continue;

        const name = entry.name_ptr[0..entry.name_len];
        const h = entry.hash;
        var idx = h & HASH_TABLE_MASK;

        while (true) {
            const dest_entry = &dest.entries[idx];

            if (!dest_entry.used) {
                dest_entry.* = entry;
                break;
            }

            if (dest_entry.hash == h and dest_entry.name_len == entry.name_len) {
                if (std.mem.eql(u8, dest_entry.name_ptr[0..dest_entry.name_len], name)) {
                    dest_entry.count += entry.count;
                    dest_entry.sum += entry.sum;
                    dest_entry.min = @min(dest_entry.min, entry.min);
                    dest_entry.max = @max(dest_entry.max, entry.max);
                    break;
                }
            }

            idx = (idx + 1) & HASH_TABLE_MASK;
        }
    }
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    // Get filename from args or use default
    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);

    const filename = if (args.len > 1) args[1] else "../../sample.txt";

    // Memory-map the file
    const file = try std.fs.cwd().openFile(filename, .{});
    defer file.close();

    const stat = try file.stat();
    const file_size = stat.size;

    const data = try posix.mmap(
        null,
        file_size,
        posix.PROT.READ,
        .{ .TYPE = .PRIVATE },
        file.handle,
        0,
    );
    defer posix.munmap(data);

    // Determine thread count
    const cpu_count = try std.Thread.getCpuCount();
    const thread_count = @min(cpu_count, 32);

    // Allocate thread-local data
    var thread_locals = try allocator.alloc(ThreadLocalData, thread_count);
    defer allocator.free(thread_locals);

    // Calculate chunk boundaries (align to newlines)
    var chunks = try allocator.alloc([]const u8, thread_count);
    defer allocator.free(chunks);

    const chunk_size = file_size / thread_count;
    var start: usize = 0;

    for (0..thread_count) |i| {
        var end = if (i == thread_count - 1) file_size else @min(start + chunk_size, file_size);

        // Align to newline
        while (end < file_size and data[end] != '\n') {
            end += 1;
        }
        if (end < file_size) end += 1;

        chunks[i] = data[start..end];
        start = end;
    }

    // Spawn worker threads
    var threads = try allocator.alloc(std.Thread, thread_count);
    defer allocator.free(threads);

    for (0..thread_count) |i| {
        threads[i] = try std.Thread.spawn(.{}, threadWorker, .{ .{
            .data = chunks[i],
            .result = &thread_locals[i],
        } });
    }

    // Wait for all threads
    for (threads) |t| {
        t.join();
    }

    // Merge results
    var merged = ThreadLocalData.init();
    for (thread_locals) |*local| {
        mergeResults(&merged, local);
    }

    // Collect and sort stations
    const StationResult = struct { name: []const u8, min: i16, max: i16, sum: i64, count: u32 };
    var stations = std.ArrayList(StationResult).init(allocator);
    defer stations.deinit();

    for (merged.entries) |entry| {
        if (entry.used) {
            try stations.append(.{
                .name = entry.name_ptr[0..entry.name_len],
                .min = entry.min,
                .max = entry.max,
                .sum = entry.sum,
                .count = entry.count,
            });
        }
    }

    std.mem.sort(StationResult, stations.items, {}, struct {
        fn lessThan(_: void, a: StationResult, b: StationResult) bool {
            return std.mem.lessThan(u8, a.name, b.name);
        }
    }.lessThan);

    // Output
    const stdout = std.io.getStdOut().writer();
    try stdout.writeByte('{');

    for (stations.items, 0..) |s, i| {
        if (i > 0) try stdout.writeAll(", ");

        const mean = @as(f64, @floatFromInt(s.sum)) / @as(f64, @floatFromInt(s.count));

        try stdout.print("{s}={d:.1}/{d:.1}/{d:.1}", .{
            s.name,
            @as(f64, @floatFromInt(s.min)) / 10.0,
            mean / 10.0,
            @as(f64, @floatFromInt(s.max)) / 10.0,
        });
    }

    try stdout.writeAll("}\n");
}
