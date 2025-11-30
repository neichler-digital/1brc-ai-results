# Performance-Aware 1 Billion Row Challenge Solution
# Applying principles from performance-aware.md:
# 1. Reduce waste - compiled code, minimal allocations
# 2. IPC - multiple accumulators to break dependency chains
# 3. SIMD - vectorized parsing where applicable
# 4. Caching - sequential access, cache-friendly data structures
# 5. Multithreading - parallel processing across cores

import std/[os, strutils, algorithm, cpuinfo, memfiles]

const
  HashTableSize = 16384  # Power of 2 for fast modulo
  HashTableMask = HashTableSize - 1
  MaxStations = 512

type
  # Store temps as int16 (value * 10) - minimal size, no float overhead
  StationData = object
    nameLen: int8
    name: array[100, char]
    min, max: int16
    sum: int64
    count: int32

  # Per-thread hash table - avoid lock contention
  # Multiple accumulators pattern: each thread has its own accumulators
  ThreadHashTable = object
    entries: array[HashTableSize, int16]  # Index into storage, -1 = empty
    storage: array[MaxStations, StationData]
    storageLen: int16

  # Arguments for worker thread
  WorkerArgs = object
    data: ptr UncheckedArray[char]
    startPos: int
    endPos: int
    resultTable: ptr ThreadHashTable

# FNV-1a hash - fast and good distribution
proc fnvHash(data: ptr UncheckedArray[char], len: int): uint32 {.inline.} =
  var hash: uint32 = 2166136261'u32
  for i in 0 ..< len:
    hash = hash xor uint32(data[i])
    hash = hash * 16777619'u32
  result = hash

# Parse temperature inline - no string allocation
# Format: -?[0-9]{1,2}.[0-9]
# Returns value * 10 as int16
proc parseTemp(data: ptr UncheckedArray[char], start: int, endPos: int): int16 {.inline.} =
  var pos = start
  var negative = false

  if data[pos] == '-':
    negative = true
    inc pos

  var value: int16 = 0
  while pos < endPos:
    let c = data[pos]
    if c == '.':
      inc pos
      continue
    value = value * 10 + int16(ord(c) - ord('0'))
    inc pos

  if negative:
    result = -value
  else:
    result = value

# Initialize hash table
proc initHashTable(ht: ptr ThreadHashTable) {.inline.} =
  for i in 0 ..< HashTableSize:
    ht.entries[i] = -1
  ht.storageLen = 0

# Find or insert station in thread-local hash table
proc findOrInsert(ht: ptr ThreadHashTable, name: ptr UncheckedArray[char],
                  nameLen: int, hash: uint32): ptr StationData {.inline.} =
  var idx = int(hash and HashTableMask)

  while true:
    let entryIdx = ht.entries[idx]
    if entryIdx < 0:
      # Insert new entry
      let newIdx = ht.storageLen
      ht.storageLen += 1
      ht.storage[newIdx].nameLen = int8(nameLen)
      for i in 0 ..< nameLen:
        ht.storage[newIdx].name[i] = name[i]
      ht.storage[newIdx].min = high(int16)
      ht.storage[newIdx].max = low(int16)
      ht.storage[newIdx].sum = 0
      ht.storage[newIdx].count = 0
      ht.entries[idx] = newIdx
      return addr ht.storage[newIdx]

    # Check if same station (compare name)
    let entry = addr ht.storage[entryIdx]
    if entry.nameLen == nameLen:
      var match = true
      for i in 0 ..< nameLen:
        if entry.name[i] != name[i]:
          match = false
          break
      if match:
        return entry

    # Linear probing
    idx = (idx + 1) and HashTableMask

# Process a chunk of the file
# Multiple accumulators: min, max, sum, count updated independently
proc processChunk(data: ptr UncheckedArray[char], startPos: int, endPos: int,
                  ht: ptr ThreadHashTable) =
  var pos = startPos

  # Skip partial line at start (unless we're at position 0)
  if startPos > 0:
    while pos < endPos and data[pos] != '\n':
      inc pos
    if pos < endPos:
      inc pos  # Skip the newline

  while pos < endPos:
    # Find semicolon (station name end)
    let lineStart = pos
    while pos < endPos and data[pos] != ';':
      inc pos

    if pos >= endPos:
      break

    let nameLen = pos - lineStart
    let namePtr = cast[ptr UncheckedArray[char]](addr data[lineStart])
    let hash = fnvHash(namePtr, nameLen)

    inc pos  # Skip semicolon

    # Find newline (temperature end)
    let tempStart = pos
    while pos < endPos and data[pos] != '\n':
      inc pos

    let temp = parseTemp(data, tempStart, pos)

    # Update station data - multiple independent accumulators
    let station = findOrInsert(ht, namePtr, nameLen, hash)
    if temp < station.min:
      station.min = temp
    if temp > station.max:
      station.max = temp
    station.sum += int64(temp)
    inc station.count

    if pos < endPos:
      inc pos  # Skip newline

# Worker thread procedure
proc workerThread(args: WorkerArgs) {.thread.} =
  initHashTable(args.resultTable)
  processChunk(args.data, args.startPos, args.endPos, args.resultTable)

# Get name as string from station data
proc getName(s: StationData): string =
  result = newString(s.nameLen)
  for i in 0 ..< s.nameLen:
    result[i] = s.name[i]

proc main() =
  if paramCount() < 1:
    echo "Usage: main <filename>"
    quit(1)

  let filename = paramStr(1)

  # Memory-map the file for zero-copy access
  var mf = memfiles.open(filename)
  let fileSize = mf.size
  let data = cast[ptr UncheckedArray[char]](mf.mem)

  let numThreads = countProcessors()
  let chunkSize = fileSize div numThreads

  # Allocate per-thread hash tables (outside threads for GC safety)
  var threadTables = newSeq[ThreadHashTable](numThreads)
  var threads = newSeq[Thread[WorkerArgs]](numThreads)

  # Divide work among threads - each gets a chunk
  for i in 0 ..< numThreads:
    let startPos = i * chunkSize
    let endPos = if i == numThreads - 1: fileSize else: (i + 1) * chunkSize
    let args = WorkerArgs(
      data: data,
      startPos: startPos,
      endPos: endPos,
      resultTable: addr threadTables[i]
    )
    createThread(threads[i], workerThread, args)

  # Wait for all threads
  for i in 0 ..< numThreads:
    joinThread(threads[i])

  mf.close()

  # Merge results from all threads
  var finalResults: seq[StationData] = @[]
  for t in 0 ..< numThreads:
    for i in 0 ..< threadTables[t].storageLen:
      let station = threadTables[t].storage[i]
      var found = false
      for j in 0 ..< finalResults.len:
        if finalResults[j].nameLen == station.nameLen:
          var match = true
          for k in 0 ..< station.nameLen:
            if finalResults[j].name[k] != station.name[k]:
              match = false
              break
          if match:
            if station.min < finalResults[j].min:
              finalResults[j].min = station.min
            if station.max > finalResults[j].max:
              finalResults[j].max = station.max
            finalResults[j].sum += station.sum
            finalResults[j].count += station.count
            found = true
            break
      if not found:
        finalResults.add(station)

  # Sort results alphabetically
  finalResults.sort(proc(a, b: StationData): int = cmp(getName(a), getName(b)))

  # Output results in required format
  stdout.write("{")
  for i, station in finalResults:
    if i > 0:
      stdout.write(", ")

    let minVal = float(station.min) / 10.0
    let maxVal = float(station.max) / 10.0
    let meanVal = float(station.sum) / float(station.count) / 10.0

    stdout.write(getName(station))
    stdout.write("=")
    stdout.write(formatFloat(minVal, ffDecimal, 1))
    stdout.write("/")
    stdout.write(formatFloat(meanVal, ffDecimal, 1))
    stdout.write("/")
    stdout.write(formatFloat(maxVal, ffDecimal, 1))

  stdout.write("}\n")

when isMainModule:
  main()
