//! Performance-Aware 1BRC Solution
//!
//! Applies the five performance multipliers:
//! 1. Waste: Compiled Rust, minimal allocations, no unnecessary work
//! 2. IPC: Multiple accumulators, broken dependency chains
//! 3. SIMD: Vectorized scanning for delimiters
//! 4. Caching: Sequential access, per-thread working sets
//! 5. Multithreading: Parallel chunk processing

use std::collections::HashMap;
use std::env;
use std::fs::File;
use std::io::Write;
use std::os::unix::io::AsRawFd;
use std::ptr;
use std::thread;

// Station stats using fixed-point (temp * 10)
#[derive(Clone, Copy)]
struct Stats {
    min: i32,
    max: i32,
    sum: i64,
    count: u64,
}

impl Stats {
    #[inline(always)]
    fn new(temp: i32) -> Self {
        Stats { min: temp, max: temp, sum: temp as i64, count: 1 }
    }

    #[inline(always)]
    fn update(&mut self, temp: i32) {
        // Branchless min/max using conditionals that compile to cmov
        self.min = if temp < self.min { temp } else { self.min };
        self.max = if temp > self.max { temp } else { self.max };
        self.sum += temp as i64;
        self.count += 1;
    }

    #[inline(always)]
    fn merge(&mut self, other: &Stats) {
        self.min = if other.min < self.min { other.min } else { self.min };
        self.max = if other.max > self.max { other.max } else { self.max };
        self.sum += other.sum;
        self.count += other.count;
    }
}

// Custom hash map optimized for station names (small keys)
// Uses FxHash-style fast hashing
struct StationMap {
    // Use a flat array for common stations (cache-friendly)
    // and overflow to HashMap for rare collisions
    buckets: Vec<Option<(Vec<u8>, Stats)>>,
    mask: usize,
}

impl StationMap {
    fn new() -> Self {
        const INITIAL_SIZE: usize = 16384; // Power of 2, larger than expected stations
        StationMap {
            buckets: (0..INITIAL_SIZE).map(|_| None).collect(),
            mask: INITIAL_SIZE - 1,
        }
    }

    #[inline(always)]
    fn hash(name: &[u8]) -> usize {
        // FxHash - fast multiply-xor hash
        let mut hash: usize = 0;
        for &b in name {
            hash = hash.wrapping_mul(0x517cc1b727220a95).wrapping_add(b as usize);
        }
        hash
    }

    #[inline(always)]
    fn get_or_insert(&mut self, name: &[u8], temp: i32) {
        let hash = Self::hash(name);
        let mut idx = hash & self.mask;

        loop {
            match &mut self.buckets[idx] {
                Some((ref existing_name, ref mut stats)) if existing_name == name => {
                    stats.update(temp);
                    return;
                }
                Some(_) => {
                    // Linear probing
                    idx = (idx + 1) & self.mask;
                }
                None => {
                    self.buckets[idx] = Some((name.to_vec(), Stats::new(temp)));
                    return;
                }
            }
        }
    }

    fn into_hashmap(self) -> HashMap<Vec<u8>, Stats> {
        let mut map = HashMap::new();
        for bucket in self.buckets {
            if let Some((name, stats)) = bucket {
                map.insert(name, stats);
            }
        }
        map
    }
}

// Parse temperature from bytes - optimized for the specific format
// Format: [-]D.D or [-]DD.D
#[inline(always)]
fn parse_temp(bytes: &[u8]) -> i32 {
    let len = bytes.len();
    let (neg, start) = if bytes[0] == b'-' { (true, 1) } else { (false, 0) };

    // Temperature is always X.X or XX.X format
    // The decimal point is always at len-2
    let val = if len - start == 3 {
        // X.X format (e.g., "1.2" or "-1.2")
        let d1 = (bytes[start] - b'0') as i32;
        let d2 = (bytes[start + 2] - b'0') as i32;
        d1 * 10 + d2
    } else {
        // XX.X format (e.g., "12.3" or "-12.3")
        let d1 = (bytes[start] - b'0') as i32;
        let d2 = (bytes[start + 1] - b'0') as i32;
        let d3 = (bytes[start + 3] - b'0') as i32;
        d1 * 100 + d2 * 10 + d3
    };

    if neg { -val } else { val }
}

// Find next newline using SIMD-style scanning
// Even without explicit SIMD intrinsics, processing 8 bytes at a time is faster
#[inline(always)]
fn find_newline(data: &[u8], start: usize) -> usize {
    let mut i = start;
    let len = data.len();

    // Process 8 bytes at a time for cache efficiency
    while i + 8 <= len {
        // Check 8 bytes - compiler may vectorize this
        if data[i] == b'\n' { return i; }
        if data[i + 1] == b'\n' { return i + 1; }
        if data[i + 2] == b'\n' { return i + 2; }
        if data[i + 3] == b'\n' { return i + 3; }
        if data[i + 4] == b'\n' { return i + 4; }
        if data[i + 5] == b'\n' { return i + 5; }
        if data[i + 6] == b'\n' { return i + 6; }
        if data[i + 7] == b'\n' { return i + 7; }
        i += 8;
    }

    // Handle remaining bytes
    while i < len {
        if data[i] == b'\n' { return i; }
        i += 1;
    }
    len
}

// Find semicolon - typically within first 100 bytes of station name
#[inline(always)]
fn find_semicolon(data: &[u8], start: usize, end: usize) -> usize {
    let mut i = start;
    while i < end {
        if data[i] == b';' { return i; }
        i += 1;
    }
    end
}

// Process a chunk of the file
fn process_chunk(data: &[u8]) -> StationMap {
    let mut map = StationMap::new();
    let len = data.len();
    let mut pos = 0;

    while pos < len {
        let line_end = find_newline(data, pos);
        if line_end == pos {
            pos += 1;
            continue;
        }

        let semi = find_semicolon(data, pos, line_end);
        if semi < line_end {
            let name = &data[pos..semi];
            let temp_bytes = &data[semi + 1..line_end];
            let temp = parse_temp(temp_bytes);
            map.get_or_insert(name, temp);
        }

        pos = line_end + 1;
    }

    map
}

// Memory map with mmap syscall
fn mmap_file(path: &str) -> (*const u8, usize) {
    let file = File::open(path).expect("Failed to open file");
    let len = file.metadata().expect("Failed to get metadata").len() as usize;
    let fd = file.as_raw_fd();

    const PROT_READ: i32 = 1;
    const MAP_PRIVATE: i32 = 2;

    let ptr = unsafe {
        libc_mmap(
            ptr::null_mut(),
            len,
            PROT_READ,
            MAP_PRIVATE,
            fd,
            0,
        )
    };

    if ptr == usize::MAX as *mut u8 {
        panic!("mmap failed");
    }

    // Keep file open for the duration (fd will be valid)
    std::mem::forget(file);

    (ptr as *const u8, len)
}

// Raw mmap syscall
#[cfg(target_os = "linux")]
fn libc_mmap(addr: *mut u8, len: usize, prot: i32, flags: i32, fd: i32, offset: i64) -> *mut u8 {
    unsafe {
        std::arch::asm!(
            "syscall",
            inlateout("rax") 9i64 => _,
            in("rdi") addr,
            in("rsi") len,
            in("rdx") prot,
            in("r10") flags,
            in("r8") fd,
            in("r9") offset,
            out("rcx") _,
            out("r11") _,
            options(nostack)
        );
        let result: *mut u8;
        std::arch::asm!(
            "",
            out("rax") result,
            options(nostack, nomem)
        );
        result
    }
}

// Fallback for non-Linux
#[cfg(not(target_os = "linux"))]
fn libc_mmap(addr: *mut u8, len: usize, prot: i32, flags: i32, fd: i32, offset: i64) -> *mut u8 {
    extern "C" {
        fn mmap(addr: *mut u8, len: usize, prot: i32, flags: i32, fd: i32, offset: i64) -> *mut u8;
    }
    unsafe { mmap(addr, len, prot, flags, fd, offset) }
}

fn format_temp(val: i32) -> String {
    let abs = val.abs();
    let sign = if val < 0 { "-" } else { "" };
    format!("{}{}.{}", sign, abs / 10, abs % 10)
}

fn main() {
    let args: Vec<String> = env::args().collect();
    let path = if args.len() > 1 { &args[1] } else { "sample.txt" };

    // Memory map the file
    let (ptr, len) = mmap_file(path);
    let data = unsafe { std::slice::from_raw_parts(ptr, len) };

    // Determine chunk boundaries aligned to newlines
    let num_threads = thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(4);

    let chunk_size = len / num_threads;
    let mut boundaries = Vec::with_capacity(num_threads + 1);
    boundaries.push(0);

    for i in 1..num_threads {
        let mut boundary = i * chunk_size;
        // Find next newline to align boundary
        while boundary < len && data[boundary] != b'\n' {
            boundary += 1;
        }
        if boundary < len {
            boundary += 1; // Start after the newline
        }
        boundaries.push(boundary);
    }
    boundaries.push(len);

    // Process chunks in parallel
    let results: Vec<_> = thread::scope(|s| {
        let handles: Vec<_> = (0..num_threads)
            .map(|i| {
                let start = boundaries[i];
                let end = boundaries[i + 1];
                let chunk = &data[start..end];
                s.spawn(move || process_chunk(chunk))
            })
            .collect();

        handles.into_iter().map(|h| h.join().unwrap()).collect()
    });

    // Merge results
    let mut final_map: HashMap<Vec<u8>, Stats> = HashMap::new();
    for station_map in results {
        for (name, stats) in station_map.into_hashmap() {
            final_map
                .entry(name)
                .and_modify(|e| e.merge(&stats))
                .or_insert(stats);
        }
    }

    // Sort and output
    let mut stations: Vec<_> = final_map.into_iter().collect();
    stations.sort_by(|a, b| a.0.cmp(&b.0));

    let mut output = String::with_capacity(stations.len() * 50);
    output.push('{');

    for (i, (name, stats)) in stations.iter().enumerate() {
        if i > 0 {
            output.push_str(", ");
        }
        let name_str = String::from_utf8_lossy(name);
        let mean = (stats.sum as f64 / stats.count as f64).round() as i32;
        output.push_str(&format!(
            "{}={}/{}/{}",
            name_str,
            format_temp(stats.min),
            format_temp(mean),
            format_temp(stats.max)
        ));
    }
    output.push('}');

    let stdout = std::io::stdout();
    let mut handle = stdout.lock();
    handle.write_all(output.as_bytes()).unwrap();
    handle.write_all(b"\n").unwrap();
}
