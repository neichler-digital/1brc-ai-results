(ns onebrc.core
  (:require [clojure.string :as str])
  (:import [java.io RandomAccessFile]
           [java.nio MappedByteBuffer]
           [java.nio.channels FileChannel FileChannel$MapMode]
           [java.nio.charset StandardCharsets]
           [java.util HashMap]
           [java.util.concurrent Executors Callable Future])
  (:gen-class))

(set! *warn-on-reflection* true)
(set! *unchecked-math* :warn-on-boxed)

;; Stats accumulator class using primitive arrays for performance
(deftype Stats [^doubles vals]
  ;; vals[0] = min, vals[1] = max, vals[2] = sum, vals[3] = count
  Object
  (toString [_]
    (let [min (aget vals 0)
          max (aget vals 1)
          sum (aget vals 2)
          cnt (aget vals 3)
          mean (/ sum cnt)]
      (format "%.1f/%.1f/%.1f" min mean max))))

(defn make-stats ^Stats [^double temp]
  (Stats. (double-array [temp temp temp 1.0])))

(defn update-stats! [^Stats stats ^double temp]
  (let [^doubles vals (.-vals stats)]
    (when (< temp (aget vals 0)) (aset vals 0 temp))
    (when (> temp (aget vals 1)) (aset vals 1 temp))
    (aset vals 2 (+ (aget vals 2) temp))
    (aset vals 3 (+ (aget vals 3) 1.0)))
  stats)

(defn merge-stats! [^Stats target ^Stats source]
  (let [^doubles tv (.-vals target)
        ^doubles sv (.-vals source)]
    (when (< (aget sv 0) (aget tv 0)) (aset tv 0 (aget sv 0)))
    (when (> (aget sv 1) (aget tv 1)) (aset tv 1 (aget sv 1)))
    (aset tv 2 (+ (aget tv 2) (aget sv 2)))
    (aset tv 3 (+ (aget tv 3) (aget sv 3))))
  target)

(defn parse-temp
  "Parse temperature from bytes. Handles formats like -12.3, 5.6, -0.1"
  ^double [^bytes buf ^long start ^long end]
  (let [negative? (= (aget buf start) (byte 45))] ; '-' = 45
    (loop [i (if negative? (inc start) start)
           result 0.0
           after-decimal false
           decimal-places 0]
      (if (>= i end)
        (let [value (if (pos? decimal-places)
                      (/ result (Math/pow 10.0 (double decimal-places)))
                      result)]
          (if negative? (- value) value))
        (let [b (aget buf i)]
          (if (= b (byte 46)) ; '.' = 46
            (recur (inc i) result true 0)
            (recur (inc i)
                   (+ (* result 10.0) (double (- b 48))) ; digit - '0'
                   after-decimal
                   (if after-decimal (inc decimal-places) 0))))))))

;; Buffer size for line processing - enough for typical lines
(def ^:const LINE_BUFFER_SIZE 256)

(defn process-buffer
  "Process a MappedByteBuffer region, returning a HashMap of station -> Stats"
  ^HashMap [^MappedByteBuffer buffer ^long len]
  (let [results (HashMap.)
        line-buf (byte-array LINE_BUFFER_SIZE)]
    (.position buffer (int 0))
    (loop [pos (long 0)
           line-pos (long 0)]
      (if (>= pos len)
        results
        (let [b (.get buffer (int pos))]
          (if (= b (byte 10)) ; newline
            (do
              ;; Find semicolon in line buffer
              (let [semi-pos (long (loop [i (long 0)]
                               (if (= (aget line-buf i) (byte 59)) ; ';' = 59
                                 i
                                 (recur (inc i)))))
                    station (String. line-buf (int 0) (int semi-pos) StandardCharsets/UTF_8)
                    temp (parse-temp line-buf (inc semi-pos) line-pos)]
                (if-let [^Stats existing (.get results station)]
                  (update-stats! existing temp)
                  (.put results station (make-stats temp))))
              (recur (inc pos) (long 0)))
            (do
              (aset line-buf (int line-pos) b)
              (recur (inc pos) (inc line-pos)))))))))

(def ^:const MAX_MAP_SIZE (- Integer/MAX_VALUE 1000))

(defn find-newline-in-buffer
  "Find newline position in buffer, returns -1 if not found"
  ^long [^MappedByteBuffer buf ^long read-size]
  (loop [i (long 0)]
    (if (>= i read-size)
      -1
      (if (= (.get buf (int i)) (byte 10))
        i
        (recur (inc i))))))

(defn find-next-newline
  "Find the position of the next newline starting from pos"
  ^long [^FileChannel channel ^long pos ^long file-size]
  (loop [current-pos pos]
    (if (>= current-pos file-size)
      file-size
      (let [read-size (min 1024 (- file-size current-pos))
            buf (.map channel FileChannel$MapMode/READ_ONLY current-pos read-size)
            found (find-newline-in-buffer buf read-size)]
        (if (neg? found)
          (recur (+ current-pos read-size))
          (+ current-pos found 1))))))

(defn compute-chunk-boundaries
  "Compute chunk boundaries aligned to newlines for parallel processing"
  [^FileChannel channel ^long file-size ^long num-chunks]
  (let [chunk-size (quot file-size num-chunks)]
    (loop [i 0
           boundaries [0]]
      (if (>= i (dec num-chunks))
        (conj boundaries file-size)
        (let [target-pos (min (* (inc i) chunk-size) file-size)
              actual-pos (find-next-newline channel target-pos file-size)]
          (recur (inc i) (conj boundaries actual-pos)))))))

(defn process-chunk-region
  "Process a region of the file from start to end, handling large regions with multiple buffers"
  ^HashMap [^FileChannel channel ^long start ^long end]
  (let [results (HashMap.)]
    (loop [pos start]
      (if (>= pos end)
        results
        (let [map-size (min MAX_MAP_SIZE (- end pos))
              buffer (.map channel FileChannel$MapMode/READ_ONLY pos map-size)
              chunk-results (process-buffer buffer map-size)]
          ;; Merge chunk results into main results
          (doseq [^java.util.Map$Entry entry (.entrySet ^HashMap chunk-results)]
            (let [station (.getKey entry)
                  ^Stats stats (.getValue entry)]
              (if-let [^Stats existing (.get results station)]
                (merge-stats! existing stats)
                (.put results station stats))))
          (recur (+ pos map-size)))))))

(defn merge-all-results
  "Merge results from all chunks"
  ^HashMap [results-list]
  (let [final-map (HashMap.)]
    (doseq [^HashMap result results-list]
      (doseq [^java.util.Map$Entry entry (.entrySet result)]
        (let [station (.getKey entry)
              ^Stats stats (.getValue entry)]
          (if-let [^Stats existing (.get final-map station)]
            (merge-stats! existing stats)
            (.put final-map station stats)))))
    final-map))

(defn process-file
  "Process the measurements file using memory-mapped I/O and parallel processing"
  [filename]
  (let [raf (RandomAccessFile. ^String filename "r")
        channel (.getChannel raf)
        file-size (.size channel)
        num-threads (.availableProcessors (Runtime/getRuntime))
        boundaries (compute-chunk-boundaries channel file-size num-threads)
        chunk-specs (partition 2 1 boundaries)
        executor (Executors/newFixedThreadPool num-threads)]

    ;; Process chunks in parallel using executor
    (let [futures (doall
                   (map (fn [[start end]]
                          (.submit executor
                                   ^Callable (fn []
                                               (process-chunk-region channel start end))))
                        chunk-specs))
          results (map (fn [^Future f] (.get f)) futures)
          _ (.shutdown executor)
          ^HashMap merged (merge-all-results results)
          sorted-entries (sort (keys merged))
          formatted (map (fn [station]
                           (str station "=" (.get merged station)))
                         sorted-entries)]
      (.close channel)
      (.close raf)
      (str "{" (str/join ", " formatted) "}"))))

(defn -main
  "Main entry point."
  [& args]
  (let [filename (or (first args) "sample.txt")]
    (println (process-file filename))))
