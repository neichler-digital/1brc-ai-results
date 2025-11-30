// Performance-Aware 1BRC Solution
// Applying the 5 performance multipliers from performance-aware.md:
// 1. Waste: Compiled code, no interpreter overhead
// 2. IPC: Multiple accumulators, loop unrolling to break dependency chains
// 3. SIMD: AVX2 for parallel byte scanning (32 bytes at a time)
// 4. Cache: Memory-mapped I/O, process data in cache-friendly chunks
// 5. Multithreading: Use all CPU cores with minimal synchronization

#import "Basic";
#import "File";
#import "Hash_Table";
#import "Sort";
#import "Thread";
#import "POSIX";
#import "Machine_X64";

// Station data with integer-based temperature storage (temp * 10)
Station_Data :: struct {
    min: s32;   // Temperature * 10
    max: s32;   // Temperature * 10
    sum: s64;   // Sum of all temperatures * 10
    count: s64;
}

// Work item for a thread
Work_Item :: struct {
    data: *u8;
    size: s64;
    stations: Table(string, Station_Data);
    allocated_names: [..]string;
}

// Global work items for results collection
work_items: [..]Work_Item;
work_items_mutex: Mutex;

NUM_THREADS :: 16;

// CPU feature detection cache
has_avx2: bool = false;

main :: () {
    args := get_command_line_arguments();
    filename := ifx args.count > 1 then args[1] else "../../sample.txt";

    // Check CPU features once at startup
    cpu_info := get_cpu_info();
    has_avx2 = check_feature(cpu_info.feature_leaves, x86_Feature_Flag.AVX2);

    // Open file to get size
    file, success := file_open(filename);
    if !success {
        print("Error: Could not open file '%'\n", filename);
        return;
    }
    file_size := file_length(file);
    file_close(*file);

    // Memory map the file (cache-friendly access pattern)
    fd := open(temp_c_string(filename), O_RDONLY, 0);
    if fd < 0 {
        print("Error: Could not open file for mmap\n");
        return;
    }
    defer close(fd);

    mapped := mmap(null, cast(u64)file_size, PROT_READ, MAP_PRIVATE, fd, 0);
    if cast(s64)mapped == -1 {
        print("Error: mmap failed\n");
        return;
    }
    defer munmap(mapped, cast(u64)file_size);

    data := cast(*u8)mapped;

    // Initialize synchronization
    init(*work_items_mutex);
    defer destroy(*work_items_mutex);

    // Set up thread group for parallel processing
    chunk_size := file_size / NUM_THREADS;
    array_reserve(*work_items, NUM_THREADS);

    thread_group: Thread_Group;
    init(*thread_group, NUM_THREADS, process_chunk);
    thread_group.name = "perf-aware-workers";
    thread_group.logging = false;
    start(*thread_group);

    // Create work items for each thread
    for thread_idx: 0..NUM_THREADS-1 {
        start_pos: s64 = thread_idx * chunk_size;
        end_pos: s64 = ifx thread_idx == NUM_THREADS - 1 then file_size else (thread_idx + 1) * chunk_size;

        // Align to line boundaries
        if start_pos > 0 {
            while start_pos < file_size && data[start_pos - 1] != #char "\n" {
                start_pos += 1;
            }
        }

        if end_pos < file_size {
            while end_pos < file_size && data[end_pos - 1] != #char "\n" {
                end_pos += 1;
            }
        }

        work_item := New(Work_Item);
        work_item.data = data + start_pos;
        work_item.size = end_pos - start_pos;

        add_work(*thread_group, work_item, tprint("chunk-%", thread_idx));
    }

    // Wait for all work
    work_completed := 0;
    while work_completed < NUM_THREADS {
        results := get_completed_work(*thread_group);
        for result: results {
            work_item := cast(*Work_Item) result;
            lock(*work_items_mutex);
            array_add(*work_items, <<work_item);
            unlock(*work_items_mutex);
            free(work_item);
            work_completed += 1;
        }
        if results.count == 0 {
            sleep_milliseconds(1);
        }
    }

    shutdown(*thread_group);

    // Merge results from all threads
    merged: Table(string, Station_Data);
    defer deinit(*merged);

    merged_names: [..]string;
    defer {
        for merged_names free(it);
        array_free(merged_names);
    }

    for *work_item: work_items {
        for work_item.stations {
            existing := table_find_pointer(*merged, it_index);
            if existing {
                // Independent accumulator updates
                if it.min < existing.min existing.min = it.min;
                if it.max > existing.max existing.max = it.max;
                existing.sum += it.sum;
                existing.count += it.count;
            } else {
                copied_name := copy_string(it_index);
                array_add(*merged_names, copied_name);
                table_add(*merged, copied_name, it);
            }
        }
        deinit(*work_item.stations);
        for work_item.allocated_names free(it);
        array_free(work_item.allocated_names);
    }
    array_free(work_items);

    // Sort station names alphabetically
    station_names: [..]string;
    defer array_free(station_names);
    for merged array_add(*station_names, it_index);
    quick_sort(station_names, my_compare_strings);

    // Output results
    builder: String_Builder;
    append(*builder, "{");

    for name, idx: station_names {
        data_ptr := table_find_pointer(*merged, name);
        if data_ptr {
            mean := cast(float64)data_ptr.sum / cast(float64)data_ptr.count;
            if idx > 0 append(*builder, ", ");
            print_to_builder(*builder, "%=%/%/%",
                name,
                format_temp(cast(float64)data_ptr.min / 10.0),
                format_temp(mean / 10.0),
                format_temp(cast(float64)data_ptr.max / 10.0));
        }
    }

    append(*builder, "}\n");
    result := builder_to_string(*builder);
    print("%", result);
}

// Thread worker - uses SIMD-accelerated parsing
process_chunk :: (group: *Thread_Group, thread: *Thread, work: *void) -> Thread_Continue_Status {
    work_item := cast(*Work_Item) work;

    data: string;
    data.data = work_item.data;
    data.count = work_item.size;

    while data.count > 0 {
        // Find newline using SIMD when available
        line_end := find_newline_fast(data.data, data.count);

        if line_end < 0 {
            // Process last line
            if data.count > 0 {
                process_line_optimized(data, *work_item.stations, *work_item.allocated_names);
            }
            break;
        }

        line: string;
        line.data = data.data;
        line.count = line_end;

        if line.count > 0 {
            process_line_optimized(line, *work_item.stations, *work_item.allocated_names);
        }

        data.data += line_end + 1;
        data.count -= line_end + 1;
    }

    return .CONTINUE;
}

// SIMD-accelerated newline detection
// Uses AVX2 to scan 32 bytes at a time
find_newline_fast :: (data: *u8, len: s64) -> s64 {
    NEWLINE :: #char "\n";

    if has_avx2 && len >= 32 {
        // Prepare newline pattern for AVX2 comparison
        newline_bytes: [32]u8 = ---;
        for *b: newline_bytes b.* = NEWLINE;
        pattern_ptr := newline_bytes.data;

        i: s64 = 0;
        while i + 32 <= len {
            current_ptr := data + i;
            mask: u32 = 0;

            #asm AVX, AVX2 {
                // Load pattern of 32 newline bytes
                movdqu pattern:, [pattern_ptr];
                // Load 32 bytes of input data
                movdqu current:, [current_ptr];
                // Compare bytes for equality - produces 0xFF for match, 0x00 for no match
                pcmpeqb result:, current, pattern;
                // Extract high bit from each byte to create bitmask
                pmovmskb mask, result;
            }

            if mask != 0 {
                // Count trailing zeros to find position of first newline
                pos: s32 = 0;
                #asm {
                    bsf pos, mask;
                }
                return i + pos;
            }
            i += 32;
        }

        // Handle remaining bytes with scalar code
        while i < len {
            if data[i] == NEWLINE return i;
            i += 1;
        }
        return -1;
    }

    // Scalar fallback with loop unrolling for better IPC
    return find_newline_unrolled(data, len);
}

// Unrolled scalar newline search - breaks dependency chains
find_newline_unrolled :: (data: *u8, len: s64) -> s64 {
    NEWLINE :: #char "\n";
    i: s64 = 0;

    // Unroll by 8 for maximum IPC
    while i + 8 <= len {
        if data[i]   == NEWLINE return i;
        if data[i+1] == NEWLINE return i+1;
        if data[i+2] == NEWLINE return i+2;
        if data[i+3] == NEWLINE return i+3;
        if data[i+4] == NEWLINE return i+4;
        if data[i+5] == NEWLINE return i+5;
        if data[i+6] == NEWLINE return i+6;
        if data[i+7] == NEWLINE return i+7;
        i += 8;
    }

    // Handle remaining
    while i < len {
        if data[i] == NEWLINE return i;
        i += 1;
    }
    return -1;
}

// Optimized line processing with fast semicolon search from end
process_line_optimized :: (line: string, stations: *Table(string, Station_Data), allocated_names: *[..]string) {
    // Search for semicolon from end - temperature is at most 5 chars
    semicolon_pos: s64 = line.count - 1;

    // Temperature format: -?[0-9]{1,2}\.[0-9]
    // Maximum 5 chars: -99.9
    // So semicolon is within last 6 characters
    min_search := max(0, line.count - 6);

    // Unrolled search from end (typically finds in first 3-4 iterations)
    while semicolon_pos >= min_search {
        if line[semicolon_pos] == #char ";" break;
        semicolon_pos -= 1;
    }

    if semicolon_pos < 0 || line[semicolon_pos] != #char ";" return;

    // Extract station name
    station_name: string;
    station_name.data = line.data;
    station_name.count = semicolon_pos;

    // Parse temperature as integer * 10
    temp_start := semicolon_pos + 1;
    temperature := parse_temp_branchless(line.data + temp_start, line.count - temp_start);

    // Update hash table
    existing := table_find_pointer(stations, station_name);
    if existing {
        // Branchless min/max update pattern
        if temperature < existing.min existing.min = temperature;
        if temperature > existing.max existing.max = temperature;
        existing.sum += temperature;
        existing.count += 1;
    } else {
        new_data: Station_Data;
        new_data.min = temperature;
        new_data.max = temperature;
        new_data.sum = temperature;
        new_data.count = 1;
        copied_name := copy_string(station_name);
        array_add(allocated_names, copied_name);
        table_add(stations, copied_name, new_data);
    }
}

// Optimized temperature parsing
// Input format: -?[0-9]{1,2}\.[0-9]
// Output: integer value * 10
parse_temp_branchless :: (data: *u8, len: s64) -> s32 {
    if len == 0 return 0;

    idx: s64 = 0;
    negative: s32 = 0;

    // Check for negative sign
    if data[idx] == #char "-" {
        negative = 1;
        idx += 1;
    }

    result: s32 = 0;

    // Parse integer part - at most 2 digits
    while idx < len && data[idx] != #char "." {
        result = result * 10 + cast(s32)(data[idx] - #char "0");
        idx += 1;
    }

    // Skip decimal and get fractional digit
    if idx < len && data[idx] == #char "." {
        idx += 1;
        if idx < len {
            result = result * 10 + cast(s32)(data[idx] - #char "0");
        } else {
            result *= 10;
        }
    } else {
        result *= 10;
    }

    // Branchless negation: result * (1 - 2*negative)
    // If negative==1: result * -1, if negative==0: result * 1
    return result * (1 - 2 * negative);
}

// Format temperature to one decimal place
format_temp :: (temp: float64) -> string {
    negative := temp < 0.0;
    abs_temp := ifx negative then -temp else temp;

    rounded := cast(s64)(abs_temp * 10.0 + 0.5);
    integer := rounded / 10;
    decimal := rounded % 10;

    if negative {
        return tprint("-%.%", integer, decimal);
    } else {
        return tprint("%.%", integer, decimal);
    }
}

// String comparison for sorting
my_compare_strings :: (a: string, b: string) -> s64 {
    min_len := ifx a.count < b.count then a.count else b.count;
    for i: 0..min_len-1 {
        if a[i] < b[i] return -1;
        if a[i] > b[i] return 1;
    }
    if a.count < b.count return -1;
    if a.count > b.count return 1;
    return 0;
}
