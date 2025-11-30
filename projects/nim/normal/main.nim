import std/[tables, strutils, algorithm, sequtils, os]

type
  StationStats = object
    minTemp: float
    maxTemp: float
    sum: float
    count: int

proc main() =
  let filename = if paramCount() > 0: paramStr(1) else: "../test_sample.txt"

  var stations = initTable[string, StationStats]()

  for line in lines(filename):
    if line.len == 0:
      continue

    let semicolonPos = line.rfind(';')
    if semicolonPos == -1:
      continue

    let stationName = line[0 ..< semicolonPos]
    let temperature = parseFloat(line[semicolonPos + 1 .. ^1])

    if stationName in stations:
      var stats = stations[stationName]
      stats.minTemp = min(stats.minTemp, temperature)
      stats.maxTemp = max(stats.maxTemp, temperature)
      stats.sum += temperature
      stats.count += 1
      stations[stationName] = stats
    else:
      stations[stationName] = StationStats(
        minTemp: temperature,
        maxTemp: temperature,
        sum: temperature,
        count: 1
      )

  var sortedNames = toSeq(stations.keys)
  sortedNames.sort()

  var output = "{"
  for i, name in sortedNames:
    if i > 0:
      output.add(", ")

    let stats = stations[name]
    let meanTemp = stats.sum / float(stats.count)

    output.add(name)
    output.add("=")
    output.add(formatFloat(stats.minTemp, ffDecimal, 1))
    output.add("/")
    output.add(formatFloat(meanTemp, ffDecimal, 1))
    output.add("/")
    output.add(formatFloat(stats.maxTemp, ffDecimal, 1))

  output.add("}")
  echo output

when isMainModule:
  main()
