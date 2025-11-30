# 1 Billion Row Challenge - High Performance Nim Solution
# Focus: Maximum performance using all available optimization techniques

import std/[os, tables, algorithm, strutils, memfiles, cpuinfo]

const
  NumBuckets = 16384  # Power of 2 for fast modulo

type
  StationData = object
    name: string
    minTemp: int32
    maxTemp: int32
    sum: int64
    count: int64

  StationMap = object
    buckets: array[NumBuckets, seq[StationData]]

  ThreadArg = object
    data: ptr UncheckedArray[char]
    startPos: int
    endPos: int
    resultIdx: int

  ThreadResult = object
    map: StationMap

var
  threadResults: ptr UncheckedArray[ThreadResult]

proc initStationMap(): StationMap =
  for i in 0 ..< NumBuckets:
    result.buckets[i] = @[]

proc hash(data: ptr UncheckedArray[char], offset: int, len: int): uint32 {.inline.} =
  ## FNV-1a hash for station names
  result = 2166136261'u32
  for i in 0 ..< len:
    result = result xor cast[uint32](data[offset + i].uint8)
    result = result * 16777619'u32

proc parseTemp(data: ptr UncheckedArray[char], offset: int, len: int): int32 {.inline.} =
  ## Parse temperature string to int32 (value * 10)
  ## Handles formats: -9.9, -99.9, 9.9, 99.9
  var pos = 0
  var negative = false

  if data[offset + pos] == '-':
    negative = true
    pos += 1

  var value: int32 = 0
  while pos < len and data[offset + pos] != '.':
    value = value * 10 + (data[offset + pos].ord - '0'.ord).int32
    pos += 1

  # Skip decimal point
  if pos < len and data[offset + pos] == '.':
    pos += 1

  # Parse fractional part (always 1 digit)
  if pos < len:
    value = value * 10 + (data[offset + pos].ord - '0'.ord).int32

  if negative:
    result = -value
  else:
    result = value

proc processChunk(data: ptr UncheckedArray[char], startPos, endPos: int, resultMap: var StationMap) =
  var pos = startPos

  while pos < endPos:
    # Find station name
    let nameStart = pos
    while pos < endPos and data[pos] != ';':
      pos += 1

    if pos >= endPos:
      break

    let nameLen = pos - nameStart

    # Skip semicolon
    pos += 1

    # Find temperature
    let tempStart = pos
    while pos < endPos and data[pos] != '\n':
      pos += 1

    let tempLen = pos - tempStart
    let temp = parseTemp(data, tempStart, tempLen)

    # Skip newline
    pos += 1

    # Hash and insert
    let h = hash(data, nameStart, nameLen)
    let bucketIdx = (h mod NumBuckets.uint32).int

    # Look for existing entry
    var found = false
    for i in 0 ..< resultMap.buckets[bucketIdx].len:
      if resultMap.buckets[bucketIdx][i].name.len == nameLen:
        var match = true
        for j in 0 ..< nameLen:
          if resultMap.buckets[bucketIdx][i].name[j] != data[nameStart + j]:
            match = false
            break
        if match:
          # Update existing
          if temp < resultMap.buckets[bucketIdx][i].minTemp:
            resultMap.buckets[bucketIdx][i].minTemp = temp
          if temp > resultMap.buckets[bucketIdx][i].maxTemp:
            resultMap.buckets[bucketIdx][i].maxTemp = temp
          resultMap.buckets[bucketIdx][i].sum += temp
          resultMap.buckets[bucketIdx][i].count += 1
          found = true
          break

    if not found:
      # Create name string
      var name = newString(nameLen)
      for i in 0 ..< nameLen:
        name[i] = data[nameStart + i]

      resultMap.buckets[bucketIdx].add(StationData(
        name: name,
        minTemp: temp,
        maxTemp: temp,
        sum: temp,
        count: 1
      ))

proc threadWorker(arg: ptr ThreadArg) {.thread.} =
  threadResults[arg.resultIdx].map = initStationMap()
  processChunk(arg.data, arg.startPos, arg.endPos, threadResults[arg.resultIdx].map)

proc findLineStart(data: ptr UncheckedArray[char], pos: int, maxPos: int): int =
  ## Find the start of the next line after pos
  result = pos
  while result < maxPos and data[result] != '\n':
    result += 1
  if result < maxPos:
    result += 1  # Skip the newline

proc formatTemp(value: int32): string =
  ## Format temperature from int32 (value * 10) to string with 1 decimal
  let absVal = abs(value)
  let intPart = absVal div 10
  let fracPart = absVal mod 10

  if value < 0:
    result = "-" & $intPart & "." & $fracPart
  else:
    result = $intPart & "." & $fracPart

proc main() =
  let filename = if paramCount() > 0: paramStr(1) else: "../../sample.txt"

  if not fileExists(filename):
    echo "File not found: ", filename
    quit(1)

  # Memory map the file
  var mf = memfiles.open(filename, mode = fmRead)
  let fileSize = mf.size
  let data = cast[ptr UncheckedArray[char]](mf.mem)

  # Determine number of threads
  let numThreads = countProcessors()

  # Allocate thread results
  threadResults = cast[ptr UncheckedArray[ThreadResult]](alloc0(sizeof(ThreadResult) * numThreads))

  # Calculate chunk boundaries (align to line boundaries)
  var chunkBoundaries: seq[int] = @[0]
  let approxChunkSize = fileSize div numThreads

  for i in 1 ..< numThreads:
    let approxPos = i * approxChunkSize
    let lineStart = findLineStart(data, approxPos, fileSize)
    if lineStart < fileSize:
      chunkBoundaries.add(lineStart)
  chunkBoundaries.add(fileSize)

  # Create and start threads
  var threads: seq[Thread[ptr ThreadArg]]
  var args: seq[ThreadArg]

  let actualThreads = chunkBoundaries.len - 1
  threads.setLen(actualThreads)
  args.setLen(actualThreads)

  for i in 0 ..< actualThreads:
    args[i] = ThreadArg(
      data: data,
      startPos: chunkBoundaries[i],
      endPos: chunkBoundaries[i + 1],
      resultIdx: i
    )
    createThread(threads[i], threadWorker, addr args[i])

  # Wait for all threads
  for i in 0 ..< threads.len:
    joinThread(threads[i])

  mf.close()

  # Merge all results
  var finalResults = initTable[string, StationData]()
  for t in 0 ..< actualThreads:
    for bucket in threadResults[t].map.buckets:
      for station in bucket:
        if finalResults.hasKey(station.name):
          var existing = finalResults[station.name]
          if station.minTemp < existing.minTemp:
            existing.minTemp = station.minTemp
          if station.maxTemp > existing.maxTemp:
            existing.maxTemp = station.maxTemp
          existing.sum += station.sum
          existing.count += station.count
          finalResults[station.name] = existing
        else:
          finalResults[station.name] = station

  dealloc(threadResults)

  # Sort and output
  var stations: seq[string] = @[]
  for name in finalResults.keys:
    stations.add(name)
  stations.sort()

  var output = "{"
  for i, name in stations:
    let s = finalResults[name]
    let minStr = formatTemp(s.minTemp)
    let meanVal = (s.sum.float / s.count.float / 10.0)
    let meanStr = formatFloat(meanVal, ffDecimal, 1)
    let maxStr = formatTemp(s.maxTemp)

    if i > 0:
      output.add(", ")
    output.add(name & "=" & minStr & "/" & meanStr & "/" & maxStr)

  output.add("}")
  echo output

when isMainModule:
  main()
