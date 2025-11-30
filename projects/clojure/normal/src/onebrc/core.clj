(ns onebrc.core
  (:require [clojure.java.io :as io]
            [clojure.string :as str])
  (:gen-class))

(defn parse-line
  "Parse a line in format 'station;temperature' and return [station temp]."
  [line]
  (let [idx (str/last-index-of line ";")]
    [(subs line 0 idx)
     (Double/parseDouble (subs line (inc idx)))]))

(defn update-stats
  "Update statistics for a station with a new temperature reading."
  [stats temp]
  (if stats
    (-> stats
        (update :min min temp)
        (update :max max temp)
        (update :sum + temp)
        (update :count inc))
    {:min temp :max temp :sum temp :count 1}))

(defn aggregate-measurements
  "Read measurements from file and aggregate by station."
  [filename]
  (with-open [rdr (io/reader filename)]
    (reduce
     (fn [acc line]
       (let [[station temp] (parse-line line)]
         (update acc station update-stats temp)))
     {}
     (line-seq rdr))))

(defn format-stats
  "Format station statistics as min/mean/max with one decimal place."
  [{:keys [min max sum count]}]
  (let [mean (/ sum count)]
    (format "%.1f/%.1f/%.1f" min mean max)))

(defn format-output
  "Format all station statistics as the required output string."
  [station-stats]
  (let [sorted-entries (sort-by key station-stats)
        formatted (map (fn [[station stats]]
                         (str station "=" (format-stats stats)))
                       sorted-entries)]
    (str "{" (str/join ", " formatted) "}")))

(defn process-file
  "Process the measurements file and return the formatted result."
  [filename]
  (-> filename
      aggregate-measurements
      format-output))

(defn -main
  "Main entry point."
  [& args]
  (let [filename (or (first args) "sample.txt")]
    (println (process-file filename))))
