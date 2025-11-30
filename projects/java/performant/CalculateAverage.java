import java.io.IOException;
import java.io.RandomAccessFile;
import java.nio.MappedByteBuffer;
import java.nio.channels.FileChannel;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.concurrent.*;

/**
 * High-performance solution for the 1 Billion Row Challenge.
 *
 * Key optimizations:
 * - Memory-mapped file I/O for zero-copy reading
 * - Parallel processing across multiple CPU cores
 * - Custom hash map to avoid HashMap overhead
 * - Direct byte parsing to avoid String allocations
 * - FNV-1a hash for fast, good distribution
 */
public class CalculateAverage {

    // Hash map size - must be power of 2 for fast modulo
    private static final int MAP_SIZE = 1 << 17; // 131072 slots
    private static final int MAP_MASK = MAP_SIZE - 1;

    public static void main(String[] args) throws Exception {
        String filename = args.length > 0 ? args[0] : "sample.txt";

        try (RandomAccessFile raf = new RandomAccessFile(filename, "r");
             FileChannel channel = raf.getChannel()) {

            long fileSize = channel.size();
            int numProcessors = Runtime.getRuntime().availableProcessors();

            // For small files, use single-threaded approach
            if (fileSize < 1_000_000) {
                MappedByteBuffer buffer = channel.map(FileChannel.MapMode.READ_ONLY, 0, fileSize);
                StationMap result = processChunk(buffer, 0, (int) fileSize);
                System.out.println(result.toResultString());
                return;
            }

            // Split file into chunks for parallel processing
            long chunkSize = fileSize / numProcessors;
            List<Future<StationMap>> futures = new ArrayList<>();
            ExecutorService executor = Executors.newFixedThreadPool(numProcessors);

            try {
                long start = 0;
                for (int i = 0; i < numProcessors; i++) {
                    long end = (i == numProcessors - 1) ? fileSize : start + chunkSize;

                    // Align chunk end to newline boundary
                    if (end < fileSize) {
                        MappedByteBuffer buffer = channel.map(FileChannel.MapMode.READ_ONLY,
                                                              end,
                                                              Math.min(200, fileSize - end));
                        while (buffer.hasRemaining() && buffer.get() != '\n') {
                            end++;
                        }
                        end++; // Include the newline
                    }

                    final long chunkStart = start;
                    final long chunkEnd = end;

                    futures.add(executor.submit(() -> {
                        MappedByteBuffer buffer = channel.map(FileChannel.MapMode.READ_ONLY,
                                                              chunkStart,
                                                              chunkEnd - chunkStart);
                        return processChunk(buffer, 0, (int)(chunkEnd - chunkStart));
                    }));

                    start = end;
                }

                // Merge results from all threads
                StationMap merged = new StationMap();
                for (Future<StationMap> future : futures) {
                    merged.merge(future.get());
                }

                System.out.println(merged.toResultString());

            } finally {
                executor.shutdown();
            }
        }
    }

    private static StationMap processChunk(MappedByteBuffer buffer, int start, int end) {
        StationMap map = new StationMap();
        byte[] nameBytes = new byte[128]; // Station names are at most 100 bytes

        int pos = start;
        while (pos < end) {
            // Parse station name
            int nameStart = pos;
            int nameLen = 0;
            int hash = 0x811c9dc5; // FNV-1a offset basis

            byte b;
            while (pos < end && (b = buffer.get(pos)) != ';') {
                nameBytes[nameLen++] = b;
                hash ^= b;
                hash *= 0x01000193; // FNV-1a prime
                pos++;
            }
            pos++; // Skip semicolon

            // Parse temperature (format: -?[0-9]{1,2}.[0-9])
            boolean negative = false;
            if (pos < end && buffer.get(pos) == '-') {
                negative = true;
                pos++;
            }

            int temp = 0;
            while (pos < end && (b = buffer.get(pos)) != '.') {
                temp = temp * 10 + (b - '0');
                pos++;
            }
            pos++; // Skip dot

            if (pos < end) {
                temp = temp * 10 + (buffer.get(pos) - '0');
                pos++;
            }

            if (negative) {
                temp = -temp;
            }

            // Skip newline
            if (pos < end && buffer.get(pos) == '\n') {
                pos++;
            }

            // Update map
            map.put(nameBytes, nameLen, hash, temp);
        }

        return map;
    }

    /**
     * Custom hash map optimized for this specific use case.
     * Uses open addressing with linear probing.
     */
    static class StationMap {
        private final Entry[] entries = new Entry[MAP_SIZE];

        void put(byte[] name, int nameLen, int hash, int temp) {
            int idx = hash & MAP_MASK;

            while (true) {
                Entry entry = entries[idx];

                if (entry == null) {
                    // New entry
                    entries[idx] = new Entry(Arrays.copyOf(name, nameLen), hash, temp);
                    return;
                }

                if (entry.hash == hash && entry.nameLen == nameLen && arrayEquals(entry.name, name, nameLen)) {
                    // Existing entry - update
                    entry.count++;
                    entry.sum += temp;
                    if (temp < entry.min) entry.min = temp;
                    if (temp > entry.max) entry.max = temp;
                    return;
                }

                // Collision - linear probe
                idx = (idx + 1) & MAP_MASK;
            }
        }

        void merge(StationMap other) {
            for (Entry entry : other.entries) {
                if (entry != null) {
                    mergeEntry(entry);
                }
            }
        }

        private void mergeEntry(Entry other) {
            int idx = other.hash & MAP_MASK;

            while (true) {
                Entry entry = entries[idx];

                if (entry == null) {
                    entries[idx] = other;
                    return;
                }

                if (entry.hash == other.hash && entry.nameLen == other.nameLen
                    && arrayEquals(entry.name, other.name, other.nameLen)) {
                    entry.count += other.count;
                    entry.sum += other.sum;
                    if (other.min < entry.min) entry.min = other.min;
                    if (other.max > entry.max) entry.max = other.max;
                    return;
                }

                idx = (idx + 1) & MAP_MASK;
            }
        }

        private static boolean arrayEquals(byte[] a, byte[] b, int len) {
            for (int i = 0; i < len; i++) {
                if (a[i] != b[i]) return false;
            }
            return true;
        }

        String toResultString() {
            // Collect all entries and sort by name
            List<Entry> allEntries = new ArrayList<>();
            for (Entry entry : entries) {
                if (entry != null) {
                    allEntries.add(entry);
                }
            }

            allEntries.sort((a, b) -> {
                String nameA = new String(a.name, StandardCharsets.UTF_8);
                String nameB = new String(b.name, StandardCharsets.UTF_8);
                return nameA.compareTo(nameB);
            });

            StringBuilder sb = new StringBuilder("{");
            boolean first = true;
            for (Entry entry : allEntries) {
                if (!first) sb.append(", ");
                first = false;

                String name = new String(entry.name, StandardCharsets.UTF_8);
                double min = entry.min / 10.0;
                double mean = Math.round((double) entry.sum / entry.count) / 10.0;
                double max = entry.max / 10.0;

                sb.append(name).append("=")
                  .append(formatTemp(min)).append("/")
                  .append(formatTemp(mean)).append("/")
                  .append(formatTemp(max));
            }
            sb.append("}");
            return sb.toString();
        }

        private String formatTemp(double temp) {
            return String.format("%.1f", temp);
        }
    }

    static class Entry {
        final byte[] name;
        final int nameLen;
        final int hash;
        int min;
        int max;
        long sum;
        long count;

        Entry(byte[] name, int hash, int initialTemp) {
            this.name = name;
            this.nameLen = name.length;
            this.hash = hash;
            this.min = initialTemp;
            this.max = initialTemp;
            this.sum = initialTemp;
            this.count = 1;
        }
    }
}
