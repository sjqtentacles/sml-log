(* log.sml *)

structure Log :> LOG =
struct
  datatype level = Debug | Info | Warn | Error

  fun levelName Debug = "debug"
    | levelName Info  = "info"
    | levelName Warn  = "warn"
    | levelName Error = "error"

  fun levelRank Debug = 0
    | levelRank Info  = 1
    | levelRank Warn  = 2
    | levelRank Error = 3

  type fields = (string * string) list
  type record = { level : level, msg : string, fields : fields }

  fun isControl c = c < #" " orelse c = #"\127"

  (* A value needs quoting if empty or containing space, quote, '=', or a
     control character. *)
  fun needsQuote s =
    s = "" orelse
    CharVector.exists
      (fn c => c = #" " orelse c = #"\"" orelse c = #"=" orelse isControl c) s

  (* \u00XX for a control character *)
  fun unicodeEscape c =
    "\\u" ^ StringCvt.padLeft #"0" 4 (String.map Char.toLower
                                       (Int.fmt StringCvt.HEX (Char.ord c)))

  (* No control character reaches the line raw: a CR or ESC in a value could
     otherwise forge a line start on a terminal. *)
  fun escape s =
    String.translate
      (fn #"\"" => "\\\""
        | #"\\" => "\\\\"
        | #"\n" => "\\n"
        | #"\r" => "\\r"
        | #"\t" => "\\t"
        | c => if isControl c then unicodeEscape c else String.str c) s

  fun renderValue s = if needsQuote s then "\"" ^ escape s ^ "\"" else s

  (* Keys follow the same quoting rule as values, so `weird key`="v" round-trips
     unambiguously rather than producing a broken `weird key=v`. *)
  fun renderKey s = if needsQuote s then "\"" ^ escape s ^ "\"" else s

  fun renderField (k, v) = renderKey k ^ "=" ^ renderValue v

  fun format ({ level, msg, fields } : record) =
    let
      val base = ["level=" ^ levelName level, "msg=" ^ renderValue msg]
      val extra = List.map renderField fields
    in
      String.concatWith " " (base @ extra)
    end

  (* Length of the well-formed UTF-8 sequence starting at a byte >= 0x80, or 0.
     Rejects overlong forms, surrogates and anything above U+10FFFF. *)
  fun utf8Length (s, i) =
    let
      fun inRange (k, lo, hi) =
        i + k < String.size s andalso
        let val b = Char.ord (String.sub (s, i + k)) in b >= lo andalso b <= hi end
      fun cont k = inRange (k, 0x80, 0xBF)
      val b = Char.ord (String.sub (s, i))
    in
      if b >= 0xC2 andalso b <= 0xDF then (if cont 1 then 2 else 0)
      else if b >= 0xE0 andalso b <= 0xEF then
        if inRange (1, if b = 0xE0 then 0xA0 else 0x80, if b = 0xED then 0x9F else 0xBF)
           andalso cont 2 then 3 else 0
      else if b >= 0xF0 andalso b <= 0xF4 then
        if inRange (1, if b = 0xF0 then 0x90 else 0x80, if b = 0xF4 then 0x8F else 0xBF)
           andalso cont 2 andalso cont 3 then 4 else 0
      else 0
    end

  (* JSON string escaping per RFC 8259. Each byte that is not part of
     well-formed UTF-8 becomes U+FFFD, so the line is always valid UTF-8. *)
  fun jsonEscape s =
    let
      fun ascii #"\"" = "\\\""
        | ascii #"\\" = "\\\\"
        | ascii #"\b" = "\\b"
        | ascii #"\f" = "\\f"
        | ascii #"\n" = "\\n"
        | ascii #"\r" = "\\r"
        | ascii #"\t" = "\\t"
        | ascii c = if c < #" " then unicodeEscape c else String.str c
      fun go (i, acc) =
        if i >= String.size s then String.concat (List.rev acc)
        else
          let val c = String.sub (s, i)
          in
            if c < #"\128" then go (i + 1, ascii c :: acc)
            else
              case utf8Length (s, i) of
                  0 => go (i + 1, "\\ufffd" :: acc)
                | len => go (i + len, String.substring (s, i, len) :: acc)
          end
    in go (0, []) end

  fun jsonStr s = "\"" ^ jsonEscape s ^ "\""

  fun formatJson ({ level, msg, fields } : record) =
    let
      val fs = String.concatWith ","
                 (List.map (fn (k, v) => jsonStr k ^ ":" ^ jsonStr v) fields)
    in
      "{\"level\":" ^ jsonStr (levelName level)
      ^ ",\"msg\":" ^ jsonStr msg
      ^ ",\"fields\":{" ^ fs ^ "}}"
    end

  type sink = string -> unit
  type logger = { min : level, sink : sink, render : record -> string,
                  bound : fields }

  fun makeWith render min sink =
    { min = min, sink = sink, render = render, bound = [] }
  fun make min sink = makeWith format min sink
  fun minLevel ({ min, ... } : logger) = min

  fun parseLevel s =
    case String.map Char.toLower s of
        "debug" => SOME Debug
      | "info"  => SOME Info
      | "warn"  => SOME Warn
      | "error" => SOME Error
      | _ => NONE

  fun setLevel ({ sink, render, bound, ... } : logger) min =
    { min = min, sink = sink, render = render, bound = bound }

  fun isEnabled ({ min, ... } : logger) level = levelRank level >= levelRank min

  fun withFields ({ min, sink, render, bound } : logger) fields =
    { min = min, sink = sink, render = render, bound = bound @ fields }

  fun log ({ min, sink, render, bound } : logger) level msg fields =
    if levelRank level >= levelRank min
    then sink (render { level = level, msg = msg, fields = bound @ fields })
    else ()

  fun debug l m f = log l Debug m f
  fun info  l m f = log l Info m f
  fun warn  l m f = log l Warn m f
  fun error l m f = log l Error m f

  fun tee sinks = fn line => List.app (fn s => s line) sinks
  fun filterSink p sink = fn line => if p line then sink line else ()

  fun capturing min =
    let
      val buf = ref ([] : string list)   (* reversed *)
      val sink = fn line => buf := line :: !buf
      val logger = make min sink
      fun lines () = List.rev (!buf)
    in
      (logger, lines)
    end
end
