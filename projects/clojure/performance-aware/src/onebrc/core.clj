(ns onebrc.core
  "Performance-aware 1BRC solution applying the five multipliers:
   1. Reduce waste: Java interop for hot paths, primitive types
   2. IPC: Multiple independent accumulators
   3. SIMD: Data layout for sequential access (JVM can auto-vectorize)
   4. Caching: Sequential memory access, chunk processing
   5. Multithreading: Parallel chunk processing with merge"
  (:import [java.io RandomAccessFile]
           [java.nio MappedByteBuffer ByteBuffer]
           [java.nio.channels FileChannel FileChannel$MapMode]
           [java.nio.charset StandardCharsets]
           [java.util HashMap]
           [java.util.concurrent Executors Callable Future])
  (:gen-class))

;; === Performance-Aware Design ===
;; - Use deftype with mutable primitive fields (no boxing)
;; - Direct MappedByteBuffer processing (minimal byte array allocation)
;; - Multiple accumulators: min, max, sum, count are independent operations
;; - Per-thread HashMap to avoid synchronization
;; - Process in 64MB sub-chunks for memory efficiency

;; Sub-chunk size: 64MB - fits comfortably in memory
(def ^:const ^long sub-chunk-size (* 64 1024 1024))

;; Maximum mmap size (slightly under 2GB)
(def ^:const ^long max-mmap-size (- Integer/MAX_VALUE 1000))

;; Stats record using double arrays for direct mutation
;; We use a primitive double array: [min, max, sum, count]
;; This keeps data contiguous in memory for cache efficiency
(deftype Stats [^doubles data]
  Object
  (toString [_]
    (let [min-val (aget data 0)
          max-val (aget data 1)
          sum (aget data 2)
          cnt (aget data 3)
          mean (/ sum cnt)]
      (format "%.1f/%.1f/%.1f"
              min-val
              (double mean)
              max-val))))

(defn make-stats ^Stats [^double val]
  (let [arr (double-array 4)]
    (aset arr 0 val)  ; min
    (aset arr 1 val)  ; max
    (aset arr 2 val)  ; sum
    (aset arr 3 1.0)  ; count
    (Stats. arr)))

(defn update-stats! [^Stats stats ^double val]
  (let [^doubles data (.data stats)]
    ;; Four independent operations - CPU can execute in parallel
    ;; No dependency chains between these operations
    (when (< val (aget data 0)) (aset data 0 val))  ; min
    (when (> val (aget data 1)) (aset data 1 val))  ; max
    (aset data 2 (+ (aget data 2) val))             ; sum
    (aset data 3 (+ (aget data 3) 1.0))))           ; count

(defn merge-stats! [^Stats a ^Stats b]
  (let [^doubles data-a (.data a)
        ^doubles data-b (.data b)]
    ;; Independent operations for IPC
    (aset data-a 0 (min (aget data-a 0) (aget data-b 0)))
    (aset data-a 1 (max (aget data-a 1) (aget data-b 1)))
    (aset data-a 2 (+ (aget data-a 2) (aget data-b 2)))
    (aset data-a 3 (+ (aget data-a 3) (aget data-b 3)))))

;; === Fast byte parsing ===
;; Parse temperature from bytes directly - no String allocation
;; Temperature format: optional '-', 1-2 digits, '.', 1 digit
(defn parse-temp-bytes ^double [^bytes buf ^long start ^long end]
  (let [first-byte (aget buf start)]
    (if (= first-byte (byte 45)) ; '-'
      ;; Negative number
      (let [len (- end start 1)]
        (if (= len 3) ; -X.Y
          (let [d1 (- (aget buf (+ start 1)) 48)
                d2 (- (aget buf (+ start 3)) 48)]
            (- (+ (* d1 1.0) (* d2 0.1))))
          ;; -XX.Y
          (let [d1 (- (aget buf (+ start 1)) 48)
                d2 (- (aget buf (+ start 2)) 48)
                d3 (- (aget buf (+ start 4)) 48)]
            (- (+ (* d1 10.0) (* d2 1.0) (* d3 0.1))))))
      ;; Positive number
      (let [len (- end start)]
        (if (= len 3) ; X.Y
          (let [d1 (- (aget buf start) 48)
                d2 (- (aget buf (+ start 2)) 48)]
            (+ (* d1 1.0) (* d2 0.1)))
          ;; XX.Y
          (let [d1 (- (aget buf start) 48)
                d2 (- (aget buf (+ start 1)) 48)
                d3 (- (aget buf (+ start 3)) 48)]
            (+ (* d1 10.0) (* d2 1.0) (* d3 0.1))))))))

;; Process a chunk of bytes - this is the hot loop
;; Uses Java HashMap for O(1) lookup
(defn process-chunk [^bytes chunk ^long chunk-len ^HashMap results]
  (loop [pos 0
         line-start 0
         semi-pos -1]
    (if (< pos chunk-len)
      (let [b (aget chunk pos)]
        (cond
          ;; Found semicolon - mark position
          (= b (byte 59))  ; ';'
          (recur (inc pos) line-start pos)

          ;; Found newline - process line
          (= b (byte 10))  ; '\n'
          (if (> semi-pos line-start)
            (let [station-name (String. chunk (int line-start) (int (- semi-pos line-start)) StandardCharsets/UTF_8)
                  temp (parse-temp-bytes chunk (inc semi-pos) pos)
                  ^Stats existing (.get results station-name)]
              (if existing
                (update-stats! existing temp)
                (.put results station-name (make-stats temp)))
              (recur (inc pos) (inc pos) -1))
            (recur (inc pos) (inc pos) -1))

          ;; Regular byte - continue
          :else
          (recur (inc pos) line-start semi-pos)))

      ;; End of chunk - handle last line if no trailing newline
      (when (and (> semi-pos line-start) (< semi-pos chunk-len))
        (let [station-name (String. chunk (int line-start) (int (- semi-pos line-start)) StandardCharsets/UTF_8)
              temp (parse-temp-bytes chunk (inc semi-pos) chunk-len)
              ^Stats existing (.get results station-name)]
          (if existing
            (update-stats! existing temp)
            (.put results station-name (make-stats temp))))))))

;; Find newline position starting from pos
(defn find-newline ^long [^FileChannel channel ^long pos ^long file-size]
  (let [search-size (min 4096 (- file-size pos))]
    (if (> search-size 0)
      (let [buf (byte-array search-size)
            mapped (.map channel FileChannel$MapMode/READ_ONLY pos search-size)]
        (.get mapped buf)
        (loop [i 0]
          (if (< i search-size)
            (if (= (aget buf i) (byte 10))
              (+ pos i 1)
              (recur (inc i)))
            ;; No newline found, continue searching
            (if (< (+ pos search-size) file-size)
              (find-newline channel (+ pos search-size) file-size)
              file-size))))
      file-size)))

;; Merge results from all threads
(defn merge-results [maps]
  (let [final-map (HashMap.)]
    (doseq [^HashMap m maps]
      (doseq [entry (.entrySet m)]
        (let [k (.getKey entry)
              ^Stats v (.getValue entry)
              ^Stats existing (.get final-map k)]
          (if existing
            (merge-stats! existing v)
            (.put final-map k v)))))
    final-map))

;; Format final output
(defn format-output [^HashMap results]
  (let [sorted-keys (sort (.keySet results))
        sb (StringBuilder. "{")]
    (loop [ks sorted-keys first? true]
      (if (seq ks)
        (let [k (first ks)
              ^Stats v (.get results k)]
          (when-not first?
            (.append sb ", "))
          (.append sb k)
          (.append sb "=")
          (.append sb (str v))
          (recur (rest ks) false))
        (do
          (.append sb "}")
          (str sb))))))

;; Process a region of the file using streaming sub-chunks
;; Each sub-chunk boundary is aligned to a newline to avoid splitting lines
(defn process-region [^FileChannel channel ^long start ^long end]
  (let [results (HashMap.)
        ;; Reusable buffer for sub-chunks - sized for max chunk + some extra
        buf (byte-array (+ sub-chunk-size 4096))]
    ;; Process the region in sub-chunks, ensuring boundaries are on newlines
    (loop [offset start]
      (when (< offset end)
        (let [remaining (- end offset)
              ;; Calculate tentative chunk end
              tentative-end (min end (+ offset sub-chunk-size))
              ;; If not at region end, find next newline
              actual-end (if (< tentative-end end)
                           (find-newline channel tentative-end end)
                           end)
              chunk-size (- actual-end offset)]
          (when (> chunk-size 0)
            ;; Map and read the chunk
            (let [map-size (min max-mmap-size chunk-size)
                  mapped (.map channel FileChannel$MapMode/READ_ONLY offset map-size)]
              (.get mapped buf 0 (int chunk-size))
              (process-chunk buf chunk-size results)))
          (recur actual-end))))
    results))

;; Main processing with parallel chunks
(defn process-file [^String file-path]
  (with-open [raf (RandomAccessFile. file-path "r")
              channel (.getChannel raf)]
    (let [file-size (.size channel)
          n-threads (.availableProcessors (Runtime/getRuntime))
          chunk-size (quot file-size n-threads)
          executor (Executors/newFixedThreadPool n-threads)]
      (try
        ;; Calculate chunk boundaries aligned to newlines
        (let [boundaries (loop [bounds [0]
                                i 1]
                           (if (< i n-threads)
                             (let [target-pos (* i chunk-size)]
                               (if (< target-pos file-size)
                                 (let [actual-end (find-newline channel target-pos file-size)]
                                   (if (< actual-end file-size)
                                     (recur (conj bounds actual-end) (inc i))
                                     (conj bounds file-size)))
                                 (conj bounds file-size)))
                             (conj bounds file-size)))
              ;; Create tasks for each chunk
              tasks (doall
                      (for [i (range (dec (count boundaries)))]
                        (let [start (nth boundaries i)
                              end (nth boundaries (inc i))]
                          (reify Callable
                            (call [_]
                              (process-region channel start end))))))]
          ;; Execute tasks in parallel
          (let [futures (.invokeAll executor tasks)
                results (mapv #(.get ^Future %) futures)
                merged (merge-results results)]
            (format-output merged)))
        (finally
          (.shutdown executor))))))

(defn -main [& args]
  (let [file-path (or (first args) "sample.txt")]
    (println (process-file file-path))))
