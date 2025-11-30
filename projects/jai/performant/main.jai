// Performance-optimized 1 Billion Row Challenge solution in Jai
// Uses: mmap, parallel processing with Thread_Group, optimized parsing

#import "Basic";
#import "File";
#import "Hash_Table";
#import "Sort";
#import "Thread";
#import "POSIX";

// Station data for min/mean/max calculations - use integers for speed
Station_Data :: struct {
    min: s32;   // Temperature * 10 (integer math is faster)
    max: s32;
    sum: s64;   // s64 to avoid overflow
    count: s64;
}

// Work item for a thread - represents a chunk of the file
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

main :: () {
    // Get filename from command line args or use default
    args := get_command_line_arguments();
    filename := ifx args.count > 1 then args[1] else "../../sample.txt";

    // Open file to get its size
    file, success := file_open(filename);
    if !success {
        print("Error: Could not open file '%'\n", filename);
        return;
    }

    file_size := file_length(file);
    file_close(*file);

    // Memory map the file
    fd := open(temp_c_string(filename), O_RDONLY, 0);
    if fd < 0 {
        print("Error: Could not open file for mmap\n");
        return;
    }
    defer close(fd);

    mapped := mmap(null, cast(u64) file_size, PROT_READ, MAP_PRIVATE, fd, 0);
    if cast(s64) mapped == -1 {
        print("Error: mmap failed\n");
        return;
    }
    defer munmap(mapped, cast(u64) file_size);

    data := cast(*u8) mapped;

    // Initialize mutex for collecting results
    init(*work_items_mutex);
    defer destroy(*work_items_mutex);

    // Create work items for each thread
    chunk_size := file_size / NUM_THREADS;
    array_reserve(*work_items, NUM_THREADS);

    // Set up thread group
    thread_group: Thread_Group;
    init(*thread_group, NUM_THREADS, process_chunk);
    thread_group.name = "1brc-workers";
    thread_group.logging = false;
    start(*thread_group);

    // Create and submit work for each chunk
    for thread_idx: 0..NUM_THREADS-1 {
        start_pos: s64 = thread_idx * chunk_size;
        end_pos: s64 = ifx thread_idx == NUM_THREADS - 1 then file_size else (thread_idx + 1) * chunk_size;

        // Adjust start to align with line boundary (except for first chunk)
        if start_pos > 0 {
            while start_pos < file_size && data[start_pos - 1] != #char "\n" {
                start_pos += 1;
            }
        }

        // Adjust end to align with line boundary
        if end_pos < file_size {
            while end_pos < file_size && data[end_pos - 1] != #char "\n" {
                end_pos += 1;
            }
        }

        // Create work item
        work_item := New(Work_Item);
        work_item.data = data + start_pos;
        work_item.size = end_pos - start_pos;

        add_work(*thread_group, work_item, tprint("chunk-%", thread_idx));
    }

    // Wait for all work to complete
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

    // Merge all results from threads
    merged: Table(string, Station_Data);
    defer deinit(*merged);

    merged_names: [..]string;
    defer {
        for merged_names {
            free(it);
        }
        array_free(merged_names);
    }

    for *work_item: work_items {
        for work_item.stations {
            existing := table_find_pointer(*merged, it_index);
            if existing {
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

        // Clean up work item
        deinit(*work_item.stations);
        for work_item.allocated_names {
            free(it);
        }
        array_free(work_item.allocated_names);
    }
    array_free(work_items);

    // Collect station names for sorting
    station_names: [..]string;
    defer array_free(station_names);

    for merged {
        array_add(*station_names, it_index);
    }

    // Sort alphabetically
    quick_sort(station_names, my_compare_strings);

    // Output results
    builder: String_Builder;
    append(*builder, "{");

    for name, idx: station_names {
        data_ptr := table_find_pointer(*merged, name);
        if data_ptr {
            mean := cast(float64) data_ptr.sum / cast(float64) data_ptr.count;

            if idx > 0 {
                append(*builder, ", ");
            }
            print_to_builder(*builder, "%=%/%/%",
                name,
                format_temp(cast(float64) data_ptr.min / 10.0),
                format_temp(mean / 10.0),
                format_temp(cast(float64) data_ptr.max / 10.0));
        }
    }

    append(*builder, "}\n");
    result := builder_to_string(*builder);
    print("%", result);
}

// Thread worker procedure
process_chunk :: (group: *Thread_Group, thread: *Thread, work: *void) -> Thread_Continue_Status {
    work_item := cast(*Work_Item) work;

    data: string;
    data.data = work_item.data;
    data.count = work_item.size;

    // Process all lines in this chunk
    while data.count > 0 {
        // Find end of line
        line_end: s64 = 0;
        while line_end < data.count && data[line_end] != #char "\n" {
            line_end += 1;
        }

        // Skip if we hit end without newline (shouldn't happen with aligned chunks)
        if line_end == data.count && data.count > 0 {
            // Process the last line without newline
            process_line_fast(data, *work_item.stations, *work_item.allocated_names);
            break;
        }

        // Get the line
        line: string;
        line.data = data.data;
        line.count = line_end;

        if line.count > 0 {
            process_line_fast(line, *work_item.stations, *work_item.allocated_names);
        }

        // Move to next line
        data.data += line_end + 1;
        data.count -= line_end + 1;
    }

    return .CONTINUE;
}

// Optimized line processing
process_line_fast :: (line: string, stations: *Table(string, Station_Data), allocated_names: *[..]string) {
    // Find the semicolon separator - search from end (temp is short)
    semicolon_pos: s64 = line.count - 1;
    while semicolon_pos > 0 && line[semicolon_pos] != #char ";" {
        semicolon_pos -= 1;
    }

    if semicolon_pos <= 0 return;

    // Extract station name
    station_name: string;
    station_name.data = line.data;
    station_name.count = semicolon_pos;

    // Parse temperature as integer (avoid float parsing)
    temp_start := semicolon_pos + 1;
    temperature := parse_temp_int(line.data + temp_start, line.count - temp_start);

    // Update station data
    existing := table_find_pointer(stations, station_name);
    if existing {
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

// Parse temperature string as integer * 10 (e.g., "-5.3" -> -53)
parse_temp_int :: (data: *u8, len: s64) -> s32 {
    if len == 0 return 0;

    idx: s64 = 0;
    negative := false;

    if data[idx] == #char "-" {
        negative = true;
        idx += 1;
    }

    result: s32 = 0;
    // Integer part
    while idx < len && data[idx] != #char "." {
        result = result * 10 + cast(s32)(data[idx] - #char "0");
        idx += 1;
    }

    // Skip decimal point and get fractional digit
    if idx < len && data[idx] == #char "." {
        idx += 1;
        if idx < len {
            result = result * 10 + cast(s32)(data[idx] - #char "0");
        } else {
            result = result * 10;
        }
    } else {
        result = result * 10;  // No decimal, still need to multiply by 10
    }

    return ifx negative then -result else result;
}

// Format temperature to one decimal place
format_temp :: (temp: float64) -> string {
    negative := temp < 0.0;
    abs_temp := ifx negative then -temp else temp;

    // Round to one decimal place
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
