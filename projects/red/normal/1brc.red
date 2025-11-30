Red [
    Title: "1 Billion Row Challenge - Normal Solution"
    Purpose: "Calculate min/mean/max temperature per weather station"
]

; Parse command line argument for file path
args: system/options/args
either empty? args [
    file-path: %../../sample.txt
][
    file-path: to-file first args
]

; Data structure to hold station statistics
; Each station maps to a block: [min sum max count]
stations: make map! []

; Read and process the file line by line
data: read/lines file-path

foreach line data [
    ; Skip empty lines
    if empty? line [continue]

    ; Parse the line: "station;temperature"
    parts: split line ";"
    if 2 <> length? parts [continue]

    station: first parts
    temp: to-float second parts

    ; Get or create station data
    either stats: select stations station [
        ; Update existing station
        stats/1: min stats/1 temp      ; min
        stats/2: stats/2 + temp        ; sum
        stats/3: max stats/3 temp      ; max
        stats/4: stats/4 + 1           ; count
    ][
        ; Create new station entry: [min sum max count]
        put stations station reduce [temp temp temp 1]
    ]
]

; Sort station names alphabetically
names: sort keys-of stations

; Format output
output: make string! 10000
append output "{"

first-entry: true
foreach name names [
    stats: select stations name
    min-val: stats/1
    sum-val: stats/2
    max-val: stats/3
    count: stats/4
    mean-val: sum-val / count

    ; Format numbers to one decimal place
    format-num: func [n][
        s: form round/to n 0.1
        ; Ensure there's always a decimal
        unless find s "." [append s ".0"]
        ; Ensure exactly one decimal digit
        pos: find s "."
        if 2 < length? pos [clear skip pos 2]
        if 2 > length? pos [append s "0"]
        s
    ]

    unless first-entry [append output ", "]
    first-entry: false

    append output rejoin [
        name "="
        format-num min-val "/"
        format-num mean-val "/"
        format-num max-val
    ]
]

append output "}"
print output
