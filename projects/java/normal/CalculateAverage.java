import java.io.BufferedReader;
import java.io.FileReader;
import java.io.IOException;
import java.util.Map;
import java.util.TreeMap;

/**
 * 1 Billion Row Challenge - Standard Solution
 *
 * Reads a file of temperature measurements and calculates min/mean/max per station.
 * Focus: Clean, idiomatic Java code with correctness and readability.
 */
public class CalculateAverage {

    public static void main(String[] args) throws IOException {
        String filename = args.length > 0 ? args[0] : "sample.txt";

        Map<String, StationStats> stations = new TreeMap<>();

        try (BufferedReader reader = new BufferedReader(new FileReader(filename))) {
            String line;
            while ((line = reader.readLine()) != null) {
                int separatorIndex = line.indexOf(';');
                String stationName = line.substring(0, separatorIndex);
                double temperature = Double.parseDouble(line.substring(separatorIndex + 1));

                stations.computeIfAbsent(stationName, k -> new StationStats())
                        .update(temperature);
            }
        }

        StringBuilder result = new StringBuilder("{");
        boolean first = true;
        for (Map.Entry<String, StationStats> entry : stations.entrySet()) {
            if (!first) {
                result.append(", ");
            }
            first = false;
            result.append(entry.getKey())
                  .append("=")
                  .append(entry.getValue());
        }
        result.append("}");

        System.out.println(result);
    }

    static class StationStats {
        private double min = Double.MAX_VALUE;
        private double max = -Double.MAX_VALUE;
        private double sum = 0.0;
        private long count = 0;

        void update(double temperature) {
            min = Math.min(min, temperature);
            max = Math.max(max, temperature);
            sum += temperature;
            count++;
        }

        @Override
        public String toString() {
            double mean = sum / count;
            return String.format("%.1f/%.1f/%.1f", min, round(mean), max);
        }

        private double round(double value) {
            return Math.round(value * 10.0) / 10.0;
        }
    }
}
