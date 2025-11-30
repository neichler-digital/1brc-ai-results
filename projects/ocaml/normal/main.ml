(* 1 Billion Row Challenge - Normal OCaml Solution
   Clean, idiomatic OCaml code for calculating min/mean/max per weather station *)

(* Station statistics: min, max, sum, count *)
type stats = {
  mutable min : float;
  mutable max : float;
  mutable sum : float;
  mutable count : int;
}

(* Create new stats initialized with a temperature value *)
let make_stats temp =
  { min = temp; max = temp; sum = temp; count = 1 }

(* Update stats with a new temperature reading *)
let update_stats stats temp =
  if temp < stats.min then stats.min <- temp;
  if temp > stats.max then stats.max <- temp;
  stats.sum <- stats.sum +. temp;
  stats.count <- stats.count + 1

(* Parse a line into station name and temperature *)
let parse_line line =
  match String.index_opt line ';' with
  | None -> None
  | Some idx ->
    let station = String.sub line 0 idx in
    let temp_str = String.sub line (idx + 1) (String.length line - idx - 1) in
    match float_of_string_opt temp_str with
    | None -> None
    | Some temp -> Some (station, temp)

(* Round a float to one decimal place *)
let round_to_one_decimal x =
  Float.round (x *. 10.0) /. 10.0

(* Format a float for output (one decimal place) *)
let format_float x =
  let rounded = round_to_one_decimal x in
  if rounded = -0.0 then "0.0"
  else Printf.sprintf "%.1f" rounded

(* Process the input file and return a hashtable of stats *)
let process_file filename =
  let table = Hashtbl.create 1000 in
  let ic = open_in filename in
  try
    while true do
      let line = input_line ic in
      match parse_line line with
      | None -> ()
      | Some (station, temp) ->
        match Hashtbl.find_opt table station with
        | None -> Hashtbl.add table station (make_stats temp)
        | Some stats -> update_stats stats temp
    done;
    table
  with End_of_file ->
    close_in ic;
    table

(* Format output as required *)
let format_output table =
  (* Get all stations and sort them *)
  let stations = Hashtbl.fold (fun k _ acc -> k :: acc) table [] in
  let sorted_stations = List.sort String.compare stations in

  (* Format each station's stats *)
  let formatted = List.map (fun station ->
    let stats = Hashtbl.find table station in
    let mean = stats.sum /. float_of_int stats.count in
    Printf.sprintf "%s=%s/%s/%s"
      station
      (format_float stats.min)
      (format_float mean)
      (format_float stats.max)
  ) sorted_stations in

  Printf.sprintf "{%s}\n" (String.concat ", " formatted)

let () =
  let filename =
    if Array.length Sys.argv > 1 then Sys.argv.(1)
    else "sample.txt"
  in
  let table = process_file filename in
  print_string (format_output table)
