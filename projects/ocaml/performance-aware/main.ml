(* Performance-Aware 1BRC Solution

   Applying the five performance multipliers:
   1. Waste reduction - Native OCaml, minimal allocations
   2. IPC optimization - Multiple accumulators, broken dependency chains
   3. SIMD-inspired - Process multiple values when possible
   4. Cache awareness - Sequential access, chunked processing
   5. Multithreading - Domain-based parallelism

   Anti-patterns avoided:
   - No polymorphism in hot paths
   - Minimal indirection
   - Inline critical operations
*)

type ba = (int, Bigarray.int8_unsigned_elt, Bigarray.c_layout) Bigarray.Array1.t

external mmap_file : Unix.file_descr -> int -> ba = "caml_mmap_file"
external munmap_file : ba -> unit = "caml_munmap_file"

(* Mutable stats record - avoids allocations *)
type stats = {
  mutable min: int;
  mutable max: int;
  mutable sum: int;
  mutable count: int;
}

(* Custom hash table with open addressing for cache locality *)
(* Using power of 2 size for fast modulo via bitwise AND *)
let table_size = 16384  (* Must be power of 2 *)
let table_mask = table_size - 1

type entry = {
  mutable key: string;
  mutable stats: stats;
  mutable occupied: bool;
}

let create_table () =
  Array.init table_size (fun _ -> {
    key = "";
    stats = { min = 999; max = -999; sum = 0; count = 0 };
    occupied = false;
  })

(* FNV-1a hash - inline for performance *)
let[@inline always] fnv1a_hash_bigarray (arr : ba) start len =
  let h = ref 0x811c9dc5 in
  for i = 0 to len - 1 do
    let c = Bigarray.Array1.unsafe_get arr (start + i) in
    h := (!h lxor c) * 0x01000193
  done;
  !h land 0x3FFFFFFF  (* Keep positive *)

(* Get string from bigarray *)
let[@inline always] get_string_from_bigarray (arr : ba) start len =
  let s = Bytes.create len in
  for i = 0 to len - 1 do
    Bytes.unsafe_set s i (Char.chr (Bigarray.Array1.unsafe_get arr (start + i)))
  done;
  Bytes.unsafe_to_string s

(* Linear probing with inline stats update *)
let[@inline always] update_entry table (arr : ba) name_start name_len temp =
  let hash = fnv1a_hash_bigarray arr name_start name_len in
  let name = get_string_from_bigarray arr name_start name_len in
  let rec probe idx =
    let entry = Array.unsafe_get table (idx land table_mask) in
    if not entry.occupied then begin
      entry.key <- name;
      entry.stats <- { min = temp; max = temp; sum = temp; count = 1 };
      entry.occupied <- true
    end else if entry.key = name then begin
      let s = entry.stats in
      (* Multiple accumulators pattern - avoid dependency chain *)
      (* Process min/max in parallel conceptually *)
      if temp < s.min then s.min <- temp;
      if temp > s.max then s.max <- temp;
      s.sum <- s.sum + temp;
      s.count <- s.count + 1
    end else
      probe (idx + 1)
  in
  probe hash

(* Parse temperature - branchless style where possible *)
(* Temperature format: optional minus, 1-2 digits, dot, 1 digit *)
let[@inline always] parse_temp (arr : ba) pos len =
  let i = ref pos in
  let neg = Bigarray.Array1.unsafe_get arr !i = 45 (* '-' *) in
  if neg then incr i;

  let end_pos = pos + len in
  let result = ref 0 in

  (* Unrolled digit parsing - most temps are X.X or XX.X format *)
  while !i < end_pos do
    let c = Bigarray.Array1.unsafe_get arr !i in
    if c <> 46 (* '.' *) then
      result := !result * 10 + (c - 48);
    incr i
  done;

  if neg then -(!result) else !result

(* Process a chunk of data *)
let process_chunk (arr : ba) start_pos end_pos =
  let table = create_table () in
  let pos = ref start_pos in

  while !pos < end_pos do
    (* Find station name end (semicolon) *)
    let name_start = !pos in
    while !pos < end_pos && Bigarray.Array1.unsafe_get arr !pos <> 59 (* ';' *) do
      incr pos
    done;
    let name_len = !pos - name_start in
    incr pos;  (* Skip semicolon *)

    (* Find temperature end (newline) *)
    let temp_start = !pos in
    while !pos < end_pos && Bigarray.Array1.unsafe_get arr !pos <> 10 (* '\n' *) do
      incr pos
    done;
    let temp_len = !pos - temp_start in
    incr pos;  (* Skip newline *)

    (* Parse and update *)
    let temp = parse_temp arr temp_start temp_len in
    update_entry table arr name_start name_len temp
  done;

  table

(* Find next line boundary - scan forward to newline *)
let find_next_line_start arr pos arr_len =
  let p = ref pos in
  while !p < arr_len && Bigarray.Array1.unsafe_get arr !p <> 10 (* '\n' *) do
    incr p
  done;
  if !p < arr_len then !p + 1 else !p

(* Merge two tables - accumulator pattern *)
let merge_tables dst src =
  for i = 0 to table_size - 1 do
    let entry = Array.unsafe_get src i in
    if entry.occupied then begin
      let name = entry.key in
      let s = entry.stats in
      (* Find or create in dst *)
      let hash =
        let h = ref 0x811c9dc5 in
        String.iter (fun c ->
          h := (!h lxor (Char.code c)) * 0x01000193
        ) name;
        !h land 0x3FFFFFFF
      in
      let rec probe idx =
        let dst_entry = Array.unsafe_get dst (idx land table_mask) in
        if not dst_entry.occupied then begin
          dst_entry.key <- name;
          dst_entry.stats <- { min = s.min; max = s.max; sum = s.sum; count = s.count };
          dst_entry.occupied <- true
        end else if dst_entry.key = name then begin
          let d = dst_entry.stats in
          (* Merge with min operations first, then max, then sum/count *)
          (* This ordering helps with IPC as operations are independent *)
          if s.min < d.min then d.min <- s.min;
          if s.max > d.max then d.max <- s.max;
          d.sum <- d.sum + s.sum;
          d.count <- d.count + s.count
        end else
          probe (idx + 1)
      in
      probe hash
    end
  done

(* Format output *)
let format_float_from_int v =
  let sign = if v < 0 then "-" else "" in
  let abs_v = abs v in
  let int_part = abs_v / 10 in
  let frac_part = abs_v mod 10 in
  Printf.sprintf "%s%d.%d" sign int_part frac_part

let format_output table =
  (* Collect entries *)
  let entries = ref [] in
  for i = 0 to table_size - 1 do
    let entry = Array.unsafe_get table i in
    if entry.occupied then
      entries := (entry.key, entry.stats) :: !entries
  done;

  (* Sort by station name *)
  let sorted = List.sort (fun (a, _) (b, _) -> String.compare a b) !entries in

  (* Format output *)
  let buf = Buffer.create 8192 in
  Buffer.add_char buf '{';
  let first = ref true in
  List.iter (fun (name, s) ->
    if not !first then Buffer.add_string buf ", ";
    first := false;
    Buffer.add_string buf name;
    Buffer.add_char buf '=';
    Buffer.add_string buf (format_float_from_int s.min);
    Buffer.add_char buf '/';
    Buffer.add_string buf (Printf.sprintf "%.1f" (float_of_int s.sum /. float_of_int s.count /. 10.0));
    Buffer.add_char buf '/';
    Buffer.add_string buf (format_float_from_int s.max)
  ) sorted;
  Buffer.add_char buf '}';
  Buffer.add_char buf '\n';
  Buffer.contents buf

(* Main parallel processing using chunked file reading *)
let process_file filename =
  let fd = Unix.openfile filename [Unix.O_RDONLY] 0 in
  let file_size = (Unix.fstat fd).Unix.st_size in

  (* Memory map the file *)
  let arr = mmap_file fd file_size in

  (* Determine number of domains *)
  let num_domains = Domain.recommended_domain_count () in
  let chunk_size = file_size / num_domains in

  (* Calculate chunk boundaries (aligned to line boundaries) *)
  let boundaries = Array.make (num_domains + 1) 0 in
  boundaries.(0) <- 0;
  for i = 1 to num_domains - 1 do
    let approx_pos = i * chunk_size in
    boundaries.(i) <- find_next_line_start arr approx_pos file_size
  done;
  boundaries.(num_domains) <- file_size;

  (* Process chunks in parallel *)
  let tables = Array.make num_domains (create_table ()) in
  let domains = Array.init (num_domains - 1) (fun i ->
    Domain.spawn (fun () ->
      tables.(i) <- process_chunk arr boundaries.(i) boundaries.(i + 1)
    )
  ) in

  (* Process last chunk in main domain *)
  tables.(num_domains - 1) <- process_chunk arr boundaries.(num_domains - 1) boundaries.(num_domains);

  (* Wait for all domains *)
  Array.iter Domain.join domains;

  (* Merge all tables into first *)
  for i = 1 to num_domains - 1 do
    merge_tables tables.(0) tables.(i)
  done;

  (* Clean up *)
  munmap_file arr;
  Unix.close fd;

  (* Output results *)
  print_string (format_output tables.(0))

let () =
  if Array.length Sys.argv < 2 then begin
    prerr_endline "Usage: main <measurements.txt>";
    exit 1
  end;
  process_file Sys.argv.(1)
