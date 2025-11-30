(* 1 Billion Row Challenge - High Performance OCaml Solution
   Using: chunked file reading, multi-core parallelism (Domain), efficient parsing *)

type stats = {
  mutable min: int;
  mutable max: int;
  mutable sum: int64;
  mutable count: int;
}

let create_stats () = { min = max_int; max = min_int; sum = 0L; count = 0 }

let update_stats stats temp =
  if temp < stats.min then stats.min <- temp;
  if temp > stats.max then stats.max <- temp;
  stats.sum <- Int64.add stats.sum (Int64.of_int temp);
  stats.count <- stats.count + 1

let merge_stats target source =
  if source.min < target.min then target.min <- source.min;
  if source.max > target.max then target.max <- source.max;
  target.sum <- Int64.add target.sum source.sum;
  target.count <- target.count + source.count

(* FNV-1a hash for bytes *)
let hash_bytes data start len =
  let h = ref 0x811c9dc5 in
  for i = start to start + len - 1 do
    h := (!h lxor (Char.code (Bytes.unsafe_get data i))) * 0x01000193;
  done;
  !h land 0x3FFFFFFF

(* Custom hash table optimized for this use case *)
module StationTable = struct
  let table_size = 16384
  let mask = table_size - 1

  type entry = {
    mutable name: string;
    mutable stats: stats;
    mutable occupied: bool;
  }

  type t = entry array

  let create () =
    Array.init table_size (fun _ ->
      { name = ""; stats = create_stats (); occupied = false })

  let find_or_create tbl data start len =
    let h = hash_bytes data start len land mask in
    let name_bytes = Bytes.sub data start len in
    let name = Bytes.unsafe_to_string name_bytes in
    let rec probe i =
      let idx = (h + i) land mask in
      let entry = tbl.(idx) in
      if not entry.occupied then begin
        entry.name <- name;
        entry.stats <- create_stats ();
        entry.occupied <- true;
        entry.stats
      end else if entry.name = name then
        entry.stats
      else
        probe (i + 1)
    in
    probe 0
end

(* Parse a temperature like "12.3" or "-5.6" - returns value * 10 *)
let parse_temp data pos len =
  let start = pos in
  let stop = pos + len in
  let negative = Bytes.unsafe_get data start = '-' in
  let i = ref (if negative then start + 1 else start) in
  let value = ref 0 in
  while !i < stop do
    let c = Bytes.unsafe_get data !i in
    if c <> '.' then
      value := !value * 10 + (Char.code c - 48);
    incr i
  done;
  if negative then -(!value) else !value

(* Process a buffer of data *)
let process_buffer tbl data len =
  let i = ref 0 in

  while !i < len do
    let name_start = !i in
    while !i < len && Bytes.unsafe_get data !i <> ';' do
      incr i
    done;

    if !i >= len then ()
    else begin
      let name_len = !i - name_start in
      incr i;

      let temp_start = !i in
      while !i < len && Bytes.unsafe_get data !i <> '\n' do
        incr i
      done;

      let temp_len = !i - temp_start in
      if !i < len then incr i;

      if name_len > 0 && temp_len > 0 then begin
        let stats = StationTable.find_or_create tbl data name_start name_len in
        let temp = parse_temp data temp_start temp_len in
        update_stats stats temp
      end
    end
  done

(* Process a file chunk *)
let process_file_chunk filename start_offset end_offset =
  let tbl = StationTable.create () in
  let ic = open_in_bin filename in
  let buffer_size = 1024 * 1024 in (* 1MB buffer *)
  let buffer = Bytes.create (buffer_size + 256) in (* Extra space for line overlap *)

  seek_in ic start_offset;

  (* If not at start, skip to next line *)
  let actual_start =
    if start_offset > 0 then begin
      (* Skip partial line *)
      try
        while input_char ic <> '\n' do () done;
        pos_in ic
      with End_of_file -> end_offset
    end else start_offset
  in

  if actual_start >= end_offset then begin
    close_in ic;
    tbl
  end else begin
    seek_in ic actual_start;
    let leftover = ref 0 in

    let rec read_loop () =
      let current_pos = pos_in ic in
      if current_pos >= end_offset then ()
      else begin
        let bytes_to_read = min buffer_size (end_offset - current_pos) in
        let bytes_read = input ic buffer !leftover bytes_to_read in
        if bytes_read = 0 then ()
        else begin
          let total_len = !leftover + bytes_read in

          (* Find last newline *)
          let rec find_last_newline i =
            if i < 0 then 0
            else if Bytes.unsafe_get buffer i = '\n' then i + 1
            else find_last_newline (i - 1)
          in

          let process_end =
            if current_pos + bytes_read >= end_offset then total_len
            else find_last_newline (total_len - 1)
          in

          if process_end > 0 then
            process_buffer tbl buffer process_end;

          (* Save leftover for next iteration *)
          let new_leftover = total_len - process_end in
          if new_leftover > 0 then
            Bytes.blit buffer process_end buffer 0 new_leftover;
          leftover := new_leftover;

          read_loop ()
        end
      end
    in

    read_loop ();
    close_in ic;
    tbl
  end

let () =
  let filename = if Array.length Sys.argv > 1 then Sys.argv.(1) else "sample.txt" in
  let num_domains = Domain.recommended_domain_count () in

  (* Get file size *)
  let ic = open_in_bin filename in
  seek_in ic 0;
  let _ = seek_in ic 0 in
  let file_size = in_channel_length ic in
  close_in ic;

  (* Calculate chunk boundaries *)
  let chunk_size = file_size / num_domains in
  let chunks = Array.init num_domains (fun i ->
    let start = i * chunk_size in
    let stop = if i = num_domains - 1 then file_size else (i + 1) * chunk_size in
    (start, stop)
  ) in

  (* Process chunks in parallel *)
  let results =
    if num_domains > 1 then begin
      let domains = Array.mapi (fun i (start, stop) ->
        if i = 0 then None
        else Some (Domain.spawn (fun () -> process_file_chunk filename start stop))
      ) chunks in

      let first_result = process_file_chunk filename (fst chunks.(0)) (snd chunks.(0)) in

      Array.mapi (fun i d ->
        if i = 0 then first_result
        else Domain.join (Option.get d)
      ) domains
    end else
      [| process_file_chunk filename 0 file_size |]
  in

  (* Merge all results *)
  let final = Hashtbl.create 1024 in

  Array.iter (fun tbl ->
    Array.iter (fun entry ->
      if entry.StationTable.occupied then begin
        match Hashtbl.find_opt final entry.StationTable.name with
        | None ->
          let s = create_stats () in
          s.min <- entry.stats.min;
          s.max <- entry.stats.max;
          s.sum <- entry.stats.sum;
          s.count <- entry.stats.count;
          Hashtbl.add final entry.name s
        | Some existing ->
          merge_stats existing entry.stats
      end
    ) tbl
  ) results;

  (* Sort and output *)
  let stations = Hashtbl.fold (fun k _ acc -> k :: acc) final [] in
  let sorted = List.sort String.compare stations in

  let format_temp t =
    let sign = if t < 0 then "-" else "" in
    let abs_t = abs t in
    Printf.sprintf "%s%d.%d" sign (abs_t / 10) (abs_t mod 10)
  in

  print_char '{';
  let first = ref true in
  List.iter (fun name ->
    let stats = Hashtbl.find final name in
    let mean = Int64.to_float stats.sum /. float_of_int stats.count in
    let mean_rounded = int_of_float (if mean >= 0.0 then mean +. 0.5 else mean -. 0.5) in
    if not !first then print_string ", ";
    first := false;
    Printf.printf "%s=%s/%s/%s" name
      (format_temp stats.min)
      (format_temp mean_rounded)
      (format_temp stats.max)
  ) sorted;
  print_string "}\n"
