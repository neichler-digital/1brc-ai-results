// High-performance solution for 1 Billion Row Challenge
// Optimizations:
// - Memory-mapped file I/O (mmap)
// - Parallel processing with multiple threads
// - Custom fast parsing (avoid allocations)
// - Fixed-point arithmetic for temperature
// - Efficient aggregation

use std::collections::HashMap;
use std::env;
use std::fs::File;
use std::os::unix::io::AsRawFd;
use std::thread;
use std::ffi::c_void;

// mmap constants for Linux
const PROT_READ: i32 = 1;
const MAP_PRIVATE: i32 = 2;
const MAP_FAILED: *mut c_void = !0usize as *mut c_void;
const MADV_SEQUENTIAL: i32 = 2;

#[cfg(target_os = "linux")]
extern "C" {
    fn mmap(addr: *mut c_void, len: usize, prot: i32, flags: i32, fd: i32, offset: i64) -> *mut c_void;
    fn munmap(addr: *mut c_void, len: usize) -> i32;
    fn madvise(addr: *mut c_void, len: usize, advice: i32) -> i32;
}

// Station statistics stored as integers (temperature * 10)
#[derive(Clone)]
struct Stats {
    min: i32,
    max: i32,
    sum: i64,
    count: u64,
}

impl Stats {
    fn new(value: i32) -> Self {
        Stats {
            min: value,
            max: value,
            sum: value as i64,
            count: 1,
        }
    }

    fn update(&mut self, value: i32) {
        if value < self.min {
            self.min = value;
        }
        if value > self.max {
            self.max = value;
        }
        self.sum += value as i64;
        self.count += 1;
    }

    fn merge(&mut self, other: &Stats) {
        if other.min < self.min {
            self.min = other.min;
        }
        if other.max > self.max {
            self.max = other.max;
        }
        self.sum += other.sum;
        self.count += other.count;
    }
}

// Parse temperature from bytes like "-12.3" or "45.6" into integer * 10
#[inline(always)]
fn parse_temp(bytes: &[u8]) -> i32 {
    let mut i = 0;
    let negative = bytes[0] == b'-';
    if negative {
        i = 1;
    }

    let mut value: i32 = 0;
    while i < bytes.len() {
        let b = bytes[i];
        if b == b'.' {
            i += 1;
            continue;
        }
        value = value * 10 + (b - b'0') as i32;
        i += 1;
    }

    if negative { -value } else { value }
}

// Format temperature from integer * 10 to string with one decimal
fn format_temp(value: i32) -> String {
    if value < 0 {
        let abs = -value;
        format!("-{}.{}", abs / 10, abs % 10)
    } else {
        format!("{}.{}", value / 10, value % 10)
    }
}

// Format mean from sum and count (sum is already in units of temp*10)
fn format_mean(sum: i64, count: u64) -> String {
    // Round to nearest 0.1 - sum is already *10, so just divide by count and round
    let mean_x10 = (sum as f64 / count as f64).round() as i64;
    if mean_x10 < 0 {
        let abs = -mean_x10;
        format!("-{}.{}", abs / 10, abs % 10)
    } else {
        format!("{}.{}", mean_x10 / 10, mean_x10 % 10)
    }
}

fn process_chunk(data: &[u8]) -> HashMap<Vec<u8>, Stats> {
    let mut map: HashMap<Vec<u8>, Stats> = HashMap::with_capacity(512);

    let mut line_start = 0;
    for i in 0..data.len() {
        if data[i] == b'\n' {
            let line = &data[line_start..i];
            if !line.is_empty() {
                // Find semicolon separator
                let mut sep_pos = 0;
                for j in 0..line.len() {
                    if line[j] == b';' {
                        sep_pos = j;
                        break;
                    }
                }

                if sep_pos > 0 {
                    let station = &line[..sep_pos];
                    let temp_bytes = &line[sep_pos + 1..];
                    let temp = parse_temp(temp_bytes);

                    if let Some(stats) = map.get_mut(station) {
                        stats.update(temp);
                    } else {
                        map.insert(station.to_vec(), Stats::new(temp));
                    }
                }
            }
            line_start = i + 1;
        }
    }

    // Handle last line without newline
    if line_start < data.len() {
        let line = &data[line_start..];
        if !line.is_empty() {
            let mut sep_pos = 0;
            for j in 0..line.len() {
                if line[j] == b';' {
                    sep_pos = j;
                    break;
                }
            }

            if sep_pos > 0 {
                let station = &line[..sep_pos];
                let temp_bytes = &line[sep_pos + 1..];
                let temp = parse_temp(temp_bytes);

                if let Some(stats) = map.get_mut(station) {
                    stats.update(temp);
                } else {
                    map.insert(station.to_vec(), Stats::new(temp));
                }
            }
        }
    }

    map
}

// Memory-mapped file wrapper
struct MappedFile {
    ptr: *const u8,
    len: usize,
}

impl MappedFile {
    fn new(file: &File) -> Self {
        let metadata = file.metadata().expect("Failed to get metadata");
        let len = metadata.len() as usize;

        let ptr = unsafe {
            mmap(
                std::ptr::null_mut(),
                len,
                PROT_READ,
                MAP_PRIVATE,
                file.as_raw_fd(),
                0,
            )
        };

        if ptr == MAP_FAILED {
            panic!("mmap failed");
        }

        // Advise the kernel that we'll read sequentially
        unsafe {
            madvise(ptr, len, MADV_SEQUENTIAL);
        }

        MappedFile {
            ptr: ptr as *const u8,
            len,
        }
    }

    fn as_slice(&self) -> &[u8] {
        unsafe { std::slice::from_raw_parts(self.ptr, self.len) }
    }
}

impl Drop for MappedFile {
    fn drop(&mut self) {
        unsafe {
            munmap(self.ptr as *mut c_void, self.len);
        }
    }
}

// Required for thread safety with scoped threads
unsafe impl Send for MappedFile {}
unsafe impl Sync for MappedFile {}

fn main() {
    let args: Vec<String> = env::args().collect();
    let filename = if args.len() > 1 {
        &args[1]
    } else {
        "../../sample.txt"
    };

    // Memory map the file
    let file = File::open(filename).expect("Failed to open file");
    let mapped = MappedFile::new(&file);
    let data = mapped.as_slice();
    let file_size = data.len();

    // For very small files, use single-threaded approach
    if file_size < 1024 * 1024 {
        let result = process_chunk(data);
        print_results(result);
        return;
    }

    // Determine number of threads
    let num_threads = thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(4);

    // Split data into chunks aligned to newlines
    let chunk_size = file_size / num_threads;
    let mut chunk_boundaries = vec![0usize];

    for i in 1..num_threads {
        let approx_pos = i * chunk_size;
        // Find next newline after approx_pos
        let mut pos = approx_pos;
        while pos < data.len() && data[pos] != b'\n' {
            pos += 1;
        }
        if pos < data.len() {
            chunk_boundaries.push(pos + 1);
        }
    }
    chunk_boundaries.push(data.len());

    // Process chunks in parallel using scoped threads
    let mut partial_results: Vec<HashMap<Vec<u8>, Stats>> = Vec::with_capacity(num_threads);

    // Use thread scope to avoid Arc overhead
    std::thread::scope(|s| {
        let mut handles = vec![];
        for i in 0..chunk_boundaries.len() - 1 {
            let start = chunk_boundaries[i];
            let end = chunk_boundaries[i + 1];

            let handle = s.spawn(move || {
                let chunk = &data[start..end];
                process_chunk(chunk)
            });
            handles.push(handle);
        }

        for handle in handles {
            partial_results.push(handle.join().unwrap());
        }
    });

    // Merge results
    let mut final_map: HashMap<Vec<u8>, Stats> = HashMap::with_capacity(512);

    for partial in partial_results {
        for (station, stats) in partial {
            if let Some(existing) = final_map.get_mut(&station) {
                existing.merge(&stats);
            } else {
                final_map.insert(station, stats);
            }
        }
    }

    print_results(final_map);
}

fn print_results(map: HashMap<Vec<u8>, Stats>) {
    // Convert to sorted vector
    let mut entries: Vec<_> = map.into_iter().collect();
    entries.sort_by(|a, b| a.0.cmp(&b.0));

    print!("{{");
    for (i, (station, stats)) in entries.iter().enumerate() {
        if i > 0 {
            print!(", ");
        }
        let station_name = String::from_utf8_lossy(station);
        let min = format_temp(stats.min);
        let mean = format_mean(stats.sum, stats.count);
        let max = format_temp(stats.max);
        print!("{}={}/{}/{}", station_name, min, mean, max);
    }
    println!("}}");
}
