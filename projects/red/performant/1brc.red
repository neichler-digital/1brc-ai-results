Red [
    Title: "1 Billion Row Challenge - Performant Solution"
    Purpose: "Calculate min/mean/max temperature per weather station with optimizations"
]

; Parse command line argument for file path
args: system/options/args
either empty? args [
    file-path: %../../sample.txt
][
    file-path: to-file first args
]

; Pre-allocate map with expected number of stations
stations: make map! 10000

; Read entire file content (faster than read/lines)
content: read file-path

; Define format-num outside loop to avoid recreation
format-num: func [n][
    s: form round/to n 0.1
    unless find s "." [append s ".0"]
    pos: find s "."
    if 2 < length? pos [clear skip pos 2]
    if 2 > length? pos [append s "0"]
    s
]

; Process using parse dialect (Red's most optimized parsing)
; Station data: [min sum max count]
station: none
temp-str: none

; Parse rule that handles both newline-terminated and end-of-file lines
parse content [
    any [
        copy station to ";" skip
        copy temp-str [to newline | to end] opt newline
        (
            temp: to-float temp-str
            either stats: select stations station [
                if temp < stats/1 [stats/1: temp]
                stats/2: stats/2 + temp
                if temp > stats/3 [stats/3: temp]
                stats/4: stats/4 + 1
            ][
                put stations station reduce [temp temp temp 1]
            ]
        )
    ]
]

; Sort station names alphabetically
names: sort keys-of stations

; Pre-allocate output buffer
output: make string! 100000
append output "{"

first-entry: true
foreach name names [
    stats: select stations name
    min-val: stats/1
    sum-val: stats/2
    max-val: stats/3
    count: stats/4
    mean-val: sum-val / count

    unless first-entry [append output ", "]
    first-entry: false

    append output name
    append output "="
    append output format-num min-val
    append output "/"
    append output format-num mean-val
    append output "/"
    append output format-num max-val
]

append output "}"
print output
