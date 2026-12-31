(* Local synthetic call-auction fixture and deterministic receipt. *)
structure AuctionReplay =
struct
  val maxBytes = 1048576
  val maxOrders = 4096

  fun fail message = raise Fail message

  fun readBounded path =
      let
        val stream = TextIO.openIn path
        val bytes = TextIO.inputN (stream, maxBytes + 1)
                    handle ex => (TextIO.closeIn stream; raise ex)
        val () = TextIO.closeIn stream
      in
        if String.size bytes > maxBytes then fail "auction input exceeds 1 MiB"
        else bytes
      end

  fun natural label raw =
      if String.size raw = 0 orelse String.size raw > 18 orelse
         not (List.all Char.isDigit (String.explode raw)) then
        fail ("invalid " ^ label)
      else case LargeInt.fromString raw of
                NONE => fail ("invalid " ^ label)
              | SOME n => n

  fun positive label raw =
      let val n = natural label raw
      in if n > 0 then n else fail (label ^ " must be positive") end

  fun parse input =
      let
        val rows = String.fields (fn c => c = #"\n") input
        val rows = case List.rev rows of "" :: rest => List.rev rest | _ => rows
        fun fields row = String.fields (fn c => c = #",") row
        val (reference, orders) =
            case rows of
                first :: rest =>
                  (case fields first of ["reference", p] => (positive "reference" p, rest)
                   | _ => fail "expected reference,<ticks>")
              | _ => fail "missing reference"
        val () = if List.length orders > maxOrders then fail "too many auction orders" else ()
        fun add (row, (book, ids, ordinal)) =
            case fields row of
                ["order", rawId, rawSide, rawPrice, rawQty, rawPeak] =>
                  let
                    val id = positive "order ID" rawId
                    val p = positive "price" rawPrice
                    val qty = positive "quantity" rawQty
                    val peak = natural "peak" rawPeak
                    val side = case rawSide of "B" => Types.Buy | "S" => Types.Sell
                              | _ => fail "invalid order side"
                    val () = if peak > qty then fail "peak exceeds quantity" else ()
                    val () = if Option.isSome (OrderBook.findOrder book id) then
                               fail "duplicate order ID" else ()
                    val kind = if peak = 0 then Types.Limit {price = p}
                               else Types.Iceberg {price = p, peak_qty = peak}
                    val ord = Order.create {
                      id = id, client_id = "LOCAL-" ^ LargeInt.toString id, symbol = "LOCAL",
                      side = side, order_type = kind, time_in_force = Types.GTC,
                      price = p, qty = qty, timestamp = LargeInt.fromInt ordinal
                    }
                  in
                    (OrderBook.insertOrder book ord, id :: ids, ordinal + 1)
                  end
              | _ => fail "expected order,<id>,<B|S>,<ticks>,<qty>,<peak>"
        val (book, ids, _) = List.foldl add (OrderBook.create "LOCAL", [], 1) orders
      in
        (reference, book, List.rev ids)
      end

  fun row fields = String.concatWith "," fields ^ "\n"
  val number = LargeInt.toString

  fun receipt input =
      let
        val (reference, book, ids) = parse input
        val counter = ref (1 : Types.match_id)
        fun nextMatchId () =
            let val id = !counter in counter := id + 1; id end
        val result = Auction.uncross {
          book = book, reference_price = reference, nextMatchId = nextMatchId, timestamp = 4097
        }
        val final = #book result
        val price = case #clearing_price result of NONE => "NONE" | SOME p => number p
        val header = row ["AUCTION", price, number (#cleared_volume result), number (#imbalance result)]
        fun trade (t : Trade.trade) =
            row ["TRADE", number (#match_id t), number (#maker_order_id t),
                 number (#taker_order_id t), number (#price t), number (#qty t)]
        fun resting id =
            case OrderBook.findOrder final id of
                NONE => NONE
              | SOME orec =>
                  SOME (row ["REST", number id, if #side orec = Types.Buy then "B" else "S",
                             number (#price orec), number (#leaves_qty orec),
                             number (#hidden_qty orec), number (#cum_qty orec)])
        val footer = row ["BOOK", Int.toString (OrderBook.totalOrders final),
                          number (OrderBook.totalVolume final)]
      in
        String.concat (header :: List.map trade (#trades result) @ List.mapPartial resting ids @ [footer])
      end

  fun run path = print (receipt (readBounded path))
end
