use std::collections::BTreeMap;
use std::fs::File;
use std::io::{BufRead, BufReader};

/// Statistics for a weather station
struct StationStats {
    min: f64,
    max: f64,
    sum: f64,
    count: u64,
}

impl StationStats {
    fn new(value: f64) -> Self {
        StationStats {
            min: value,
            max: value,
            sum: value,
            count: 1,
        }
    }

    fn update(&mut self, value: f64) {
        if value < self.min {
            self.min = value;
        }
        if value > self.max {
            self.max = value;
        }
        self.sum += value;
        self.count += 1;
    }

    fn mean(&self) -> f64 {
        self.sum / self.count as f64
    }
}

/// Round a floating point number to one decimal place
fn round_to_one_decimal(value: f64) -> f64 {
    (value * 10.0).round() / 10.0
}

/// Format a number for output, ensuring one decimal place
fn format_value(value: f64) -> String {
    let rounded = round_to_one_decimal(value);
    format!("{:.1}", rounded)
}

fn main() {
    // Get the filename from command line arguments
    let args: Vec<String> = std::env::args().collect();
    let filename = args.get(1).map(|s| s.as_str()).unwrap_or("sample.txt");

    // Open the file
    let file = File::open(filename).expect("Failed to open file");
    let reader = BufReader::new(file);

    // Use BTreeMap for automatic alphabetical sorting
    let mut stations: BTreeMap<String, StationStats> = BTreeMap::new();

    // Process each line
    for line in reader.lines() {
        let line = line.expect("Failed to read line");

        // Skip empty lines
        if line.is_empty() {
            continue;
        }

        // Split on semicolon
        if let Some((name, temp_str)) = line.split_once(';') {
            let temperature: f64 = temp_str.parse().expect("Failed to parse temperature");

            // Update or create station stats
            stations
                .entry(name.to_string())
                .and_modify(|stats| stats.update(temperature))
                .or_insert_with(|| StationStats::new(temperature));
        }
    }

    // Build output string
    let mut output = String::from("{");
    let mut first = true;

    for (name, stats) in &stations {
        if !first {
            output.push_str(", ");
        }
        first = false;

        output.push_str(&format!(
            "{}={}/{}/{}",
            name,
            format_value(stats.min),
            format_value(stats.mean()),
            format_value(stats.max)
        ));
    }

    output.push('}');
    println!("{}", output);
}
