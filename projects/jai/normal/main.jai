#import "Basic";
#import "File";
#import "Hash_Table";
#import "Sort";

// Station data for min/mean/max calculations
Station_Data :: struct {
    min: float64;
    max: float64;
    sum: float64;
    count: s64;
}

BUFFER_SIZE :: 1024 * 1024;  // 1MB buffer

main :: () {
    // Get filename from command line args or use default
    args := get_command_line_arguments();
    filename := ifx args.count > 1 then args[1] else "../../sample.txt";

    // Open the file
    file, success := file_open(filename);
    if !success {
        print("Error: Could not open file '%'\n", filename);
        return;
    }
    defer file_close(*file);

    // Hash table to store station data
    stations: Table(string, Station_Data);
    defer deinit(*stations);

    // Free allocated station name strings at the end
    allocated_names: [..]string;
    defer {
        for allocated_names {
            free(it);
        }
        array_free(allocated_names);
    }

    // Allocate buffer
    buffer: [BUFFER_SIZE]u8;
    leftover: [..]u8;  // For incomplete lines at buffer boundary
    defer array_free(leftover);

    combined: [..]u8;  // Reusable buffer for combining leftover + new data
    defer array_free(combined);

    while true {
        // Read a chunk
        read_success, bytes_read := file_read(file, buffer.data, BUFFER_SIZE);
        if !read_success || bytes_read <= 0 break;

        // Combine leftover from previous chunk with new data
        chunk: string;
        if leftover.count > 0 {
            // Need to combine leftover with new buffer
            array_reset(*combined);
            array_reserve(*combined, leftover.count + bytes_read);
            for leftover {
                array_add(*combined, it);
            }
            for i: 0..bytes_read-1 {
                array_add(*combined, buffer[i]);
            }
            chunk.data = combined.data;
            chunk.count = combined.count;
            array_reset(*leftover);
        } else {
            chunk.data = buffer.data;
            chunk.count = bytes_read;
        }

        process_chunk(chunk, *stations, *leftover, *allocated_names);
    }

    // Process any remaining leftover (last line without newline)
    if leftover.count > 0 {
        last_line: string;
        last_line.data = leftover.data;
        last_line.count = leftover.count;
        process_line(last_line, *stations, *allocated_names);
    }

    // Collect station names for sorting
    station_names: [..]string;
    defer array_free(station_names);

    for stations {
        array_add(*station_names, it_index);
    }

    // Sort alphabetically
    quick_sort(station_names, my_compare_strings);

    // Output results
    builder: String_Builder;
    append(*builder, "{");

    for name, idx: station_names {
        data_ptr := table_find_pointer(*stations, name);
        if data_ptr {
            mean := data_ptr.sum / cast(float64) data_ptr.count;

            if idx > 0 {
                append(*builder, ", ");
            }
            print_to_builder(*builder, "%=%/%/%",
                name,
                format_temp(data_ptr.min),
                format_temp(mean),
                format_temp(data_ptr.max));
        }
    }

    append(*builder, "}\n");
    result := builder_to_string(*builder);
    print("%", result);
}

// Process a chunk of data, leaving incomplete line in leftover
process_chunk :: (chunk: string, stations: *Table(string, Station_Data), leftover: *[..]u8, allocated_names: *[..]string) {
    data := chunk;

    while data.count > 0 {
        // Find end of line
        line_end := 0;
        while line_end < data.count && data[line_end] != #char "\n" {
            line_end += 1;
        }

        // If no newline found, save as leftover
        if line_end == data.count {
            for i: 0..data.count-1 {
                array_add(leftover, data[i]);
            }
            break;
        }

        // Get the line
        line: string;
        line.data = data.data;
        line.count = line_end;

        // Process the line
        if line.count > 0 {
            process_line(line, stations, allocated_names);
        }

        // Move to next line
        data.data += line_end + 1;
        data.count -= line_end + 1;
    }
}

// Process a single line
process_line :: (line: string, stations: *Table(string, Station_Data), allocated_names: *[..]string) {
    // Find the semicolon separator
    semicolon_pos := 0;
    while semicolon_pos < line.count && line[semicolon_pos] != #char ";" {
        semicolon_pos += 1;
    }

    if semicolon_pos < line.count {
        // Extract station name
        station_name: string;
        station_name.data = line.data;
        station_name.count = semicolon_pos;

        // Extract temperature string
        temp_str: string;
        temp_str.data = line.data + semicolon_pos + 1;
        temp_str.count = line.count - semicolon_pos - 1;

        // Parse temperature
        temperature := parse_float(temp_str);

        // Update station data
        existing := table_find_pointer(stations, station_name);
        if existing {
            if temperature < existing.min  existing.min = temperature;
            if temperature > existing.max  existing.max = temperature;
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
}

// Parse a float from a string manually
parse_float :: (s: string) -> float64 {
    if s.count == 0 return 0.0;

    negative := false;
    idx := 0;

    if s[0] == #char "-" {
        negative = true;
        idx = 1;
    }

    integer_part: float64 = 0.0;
    while idx < s.count && s[idx] != #char "." {
        integer_part = integer_part * 10.0 + cast(float64)(s[idx] - #char "0");
        idx += 1;
    }

    decimal_part: float64 = 0.0;
    decimal_divisor: float64 = 1.0;

    if idx < s.count && s[idx] == #char "." {
        idx += 1;
        while idx < s.count {
            decimal_part = decimal_part * 10.0 + cast(float64)(s[idx] - #char "0");
            decimal_divisor *= 10.0;
            idx += 1;
        }
    }

    result := integer_part + decimal_part / decimal_divisor;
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
