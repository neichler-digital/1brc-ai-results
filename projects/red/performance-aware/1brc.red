Red [
    Title: "1 Billion Row Challenge - Performance-Aware Solution"
    Purpose: {
        Implementation using performance-aware programming principles:

        1. REDUCE WASTE:
           - Use integers * 10 instead of floats (avoid expensive float operations)
           - Parse dialect (Red's compiled-like parsing DSL)
           - Minimize object creation in hot path
           - Pre-allocate all buffers

        2. MAXIMIZE IPC:
           - Independent accumulators for min/sum/max/count
           - No dependency chains between accumulator updates

        3. CACHE OPTIMIZATION:
           - Sequential memory access pattern
           - Keep station data compact

        4. AVOID ANTI-PATTERNS:
           - No function calls in inner loop
           - No polymorphism/indirection
           - Inline all hot path operations
    }
]

; Get file path from command line
file-path: to-file system/options/args/1

; Pre-allocate map - larger initial size avoids rehashing
stations: make map! 1024

; Read entire file at once - single I/O operation
data: read file-path

; Parse temperature string to integer * 10
; Inline this logic in parse action for performance
; "-12.3" -> -123, "4.5" -> 45

; Pre-declare variables outside loop to avoid allocation
sta: none
tmp: none
neg: false
val: 0
entry: none
i: 0
c: 0

; Use parse dialect - Red's most efficient parsing mechanism
; This compiles to more efficient bytecode than manual iteration
parse data [
    any [
        ; Copy station name (up to semicolon)
        copy sta to ";" skip
        ; Copy temperature string (up to newline or end)
        copy tmp [to newline | to end] opt newline
        (
            ; === Parse temperature to int*10 (inline for speed) ===
            neg: false
            val: 0
            i: 1
            ; Check for negative sign
            if tmp/1 = #"-" [
                neg: true
                i: 2
            ]
            ; Parse digits, skip decimal point
            while [i <= length? tmp] [
                c: tmp/:i
                if c <> #"." [
                    val: (val * 10) + (to-integer c) - 48
                ]
                i: i + 1
            ]
            if neg [val: 0 - val]

            ; === Update station data with multiple accumulators ===
            ; Entry format: [count min max sum]
            ; Independent accumulators for IPC optimization
            entry: select stations sta
            either entry [
                ; Update count (accumulator 1)
                entry/1: entry/1 + 1
                ; Update min (accumulator 2) - independent
                if val < entry/2 [entry/2: val]
                ; Update max (accumulator 3) - independent
                if val > entry/3 [entry/3: val]
                ; Update sum (accumulator 4) - independent
                entry/4: entry/4 + val
            ][
                ; New station: [count min max sum]
                put stations sta reduce [1 val val val]
            ]
        )
    ]
]

; === Output phase - pre-allocate buffer ===
result: make string! 50000
append result "{"

; Sort keys
sorted: sort keys-of stations

; Format integer*10 as decimal with 1 digit
; Example: 123 -> "12.3", -45 -> "-4.5"
; Inline format logic for each value
first?: true
foreach name sorted [
    entry: select stations name

    unless first? [append result ", "]
    first?: false

    ; name=min/mean/max
    append result name
    append result "="

    ; Format min (entry/2)
    val: entry/2
    either val < 0 [
        append result "-"
        val: 0 - val
    ][]
    append result form (val / 10)
    append result "."
    append result form (val // 10)
    append result "/"

    ; Format mean (entry/4 / entry/1)
    val: entry/4 / entry/1  ; integer division
    either val < 0 [
        append result "-"
        val: 0 - val
    ][]
    append result form (val / 10)
    append result "."
    append result form (val // 10)
    append result "/"

    ; Format max (entry/3)
    val: entry/3
    either val < 0 [
        append result "-"
        val: 0 - val
    ][]
    append result form (val / 10)
    append result "."
    append result form (val // 10)
]

append result "}"
print result
