#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdbool.h>

#define MAX_STATIONS 10000
#define MAX_NAME_LEN 128
#define LINE_BUFFER_SIZE 256

typedef struct {
    char name[MAX_NAME_LEN];
    double min;
    double max;
    double sum;
    long count;
} Station;

typedef struct {
    Station stations[MAX_STATIONS];
    int num_stations;
} StationMap;

static StationMap station_map = { .num_stations = 0 };

static int find_or_create_station(const char *name) {
    for (int i = 0; i < station_map.num_stations; i++) {
        if (strcmp(station_map.stations[i].name, name) == 0) {
            return i;
        }
    }

    if (station_map.num_stations >= MAX_STATIONS) {
        fprintf(stderr, "Error: Too many stations\n");
        exit(1);
    }

    int idx = station_map.num_stations++;
    strncpy(station_map.stations[idx].name, name, MAX_NAME_LEN - 1);
    station_map.stations[idx].name[MAX_NAME_LEN - 1] = '\0';
    station_map.stations[idx].min = 1000.0;
    station_map.stations[idx].max = -1000.0;
    station_map.stations[idx].sum = 0.0;
    station_map.stations[idx].count = 0;

    return idx;
}

static void update_station(int idx, double temp) {
    Station *s = &station_map.stations[idx];
    if (temp < s->min) s->min = temp;
    if (temp > s->max) s->max = temp;
    s->sum += temp;
    s->count++;
}

static int compare_stations(const void *a, const void *b) {
    const Station *sa = (const Station *)a;
    const Station *sb = (const Station *)b;
    return strcmp(sa->name, sb->name);
}

static double round_to_one_decimal(double value) {
    return (long)(value * 10.0 + (value >= 0 ? 0.5 : -0.5)) / 10.0;
}

int main(int argc, char *argv[]) {
    const char *filename = "sample.txt";
    if (argc > 1) {
        filename = argv[1];
    }

    FILE *file = fopen(filename, "r");
    if (!file) {
        fprintf(stderr, "Error: Cannot open file '%s'\n", filename);
        return 1;
    }

    char line[LINE_BUFFER_SIZE];
    while (fgets(line, sizeof(line), file)) {
        // Remove newline
        size_t len = strlen(line);
        if (len > 0 && line[len - 1] == '\n') {
            line[len - 1] = '\0';
            len--;
        }
        if (len == 0) continue;

        // Find the semicolon separator
        char *semicolon = strchr(line, ';');
        if (!semicolon) continue;

        *semicolon = '\0';
        const char *name = line;
        const char *temp_str = semicolon + 1;

        double temp = atof(temp_str);

        int idx = find_or_create_station(name);
        update_station(idx, temp);
    }

    fclose(file);

    // Sort stations by name
    qsort(station_map.stations, station_map.num_stations, sizeof(Station), compare_stations);

    // Output results
    printf("{");
    for (int i = 0; i < station_map.num_stations; i++) {
        Station *s = &station_map.stations[i];
        double mean = s->sum / s->count;

        double min_rounded = round_to_one_decimal(s->min);
        double mean_rounded = round_to_one_decimal(mean);
        double max_rounded = round_to_one_decimal(s->max);

        if (i > 0) printf(", ");
        printf("%s=%.1f/%.1f/%.1f", s->name, min_rounded, mean_rounded, max_rounded);
    }
    printf("}\n");

    return 0;
}
