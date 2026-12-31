(* test_engine.sml
 * Comprehensive test cases for Matching Engine, Allocations, and Call Auctions.
 *)

val _ = use "test/test_framework.sig";
val _ = use "test/test_framework.sml";
val _ = use "src/core/result.sig";
val _ = use "src/core/result.sml";
val _ = use "src/core/types.sig";
val _ = use "src/core/types.sml";
val _ = use "src/core/word_util.sig";
val _ = use "src/core/word_util.sml";
val _ = use "src/core/fifo_queue.sig";
val _ = use "src/core/fifo_queue.sml";
val _ = use "src/core/red_black_map.sig";
val _ = use "src/core/red_black_map.sml";
val _ = use "src/core/byte_buffer.sig";
val _ = use "src/core/byte_buffer.sml";
val _ = use "src/core/time_util.sig";
val _ = use "src/core/time_util.sml";
val _ = use "src/core/ring_buffer.sig";
val _ = use "src/core/ring_buffer.sml";
val _ = use "src/book/order.sig";
val _ = use "src/book/order.sml";
val _ = use "src/book/price_level.sig";
val _ = use "src/book/price_level.sml";
val _ = use "src/book/order_book.sig";
val _ = use "src/book/order_book.sml";
val _ = use "src/book/book_manager.sig";
val _ = use "src/book/book_manager.sml";
val _ = use "src/engine/trade.sig";
val _ = use "src/engine/trade.sml";
val _ = use "src/engine/matching_policy.sig";
val _ = use "src/engine/matching_policy.sml";
val _ = use "src/engine/circuit_breaker.sig";
val _ = use "src/engine/circuit_breaker.sml";
val _ = use "src/engine/matcher.sig";
val _ = use "src/engine/matcher.sml";
val _ = use "src/engine/auction.sig";
val _ = use "src/engine/auction.sml";

val matchIdCounter = ref (1 : LargeInt.int)
fun nextMatchId () : LargeInt.int =
    let val id = !matchIdCounter in matchIdCounter := id + 1; id end;

val _ = TestFramework.runSuite ("Matching Engine FIFO Execution Tests", fn () =>
  let
    val b = OrderBook.create "AAPL"
    val pAsk = valOf (Types.priceFromString "100.00")
    val pAskHigh = valOf (Types.priceFromString "100.50")
    val pBid = valOf (Types.priceFromString "100.00")

    (* Populate asks: 50 lots from C1, 100 lots from C2 at 100.00 *)
    val ask1 = Order.create { id = 1, client_id = "C1", symbol = "AAPL", side = Types.Sell, order_type = Types.Limit { price = pAsk }, time_in_force = Types.GTC, price = pAsk, qty = 50, timestamp = 10 }
    val ask2 = Order.create { id = 2, client_id = "C2", symbol = "AAPL", side = Types.Sell, order_type = Types.Limit { price = pAsk }, time_in_force = Types.GTC, price = pAsk, qty = 100, timestamp = 20 }
    val ask3 = Order.create { id = 3, client_id = "C3", symbol = "AAPL", side = Types.Sell, order_type = Types.Limit { price = pAskHigh }, time_in_force = Types.GTC, price = pAskHigh, qty = 200, timestamp = 30 }

    val b = OrderBook.insertOrder b ask1
    val b = OrderBook.insertOrder b ask2
    val b = OrderBook.insertOrder b ask3

    (* Aggressive buy order: 120 lots at 100.00 *)
    val aggBuy = Order.create { id = 10, client_id = "TAKER", symbol = "AAPL", side = Types.Buy, order_type = Types.Limit { price = pBid }, time_in_force = Types.GTC, price = pBid, qty = 120, timestamp = 100 }

    val res = Matcher.processOrder {
      book = b,
      order = aggBuy,
      policy = MatchingPolicy.Fifo,
      nextMatchId = nextMatchId,
      timestamp = 100
    }
  in
    TestFramework.assertEqualInt ("Number of trades generated", 2, List.length (#trades res));
    TestFramework.assertEqualLargeInt ("Taker remaining leaves", 0, #leaves_qty (#order res));
    TestFramework.assert ("Taker is filled", Order.isFilled (#order res));

    let
      val t1 = List.nth (#trades res, 0)
      val t2 = List.nth (#trades res, 1)
    in
      TestFramework.assertEqualLargeInt ("Trade 1 fills C1 entirely (50)", 50, #qty t1);
      TestFramework.assertEqualLargeInt ("Trade 1 maker ID is 1", 1, #maker_order_id t1);
      TestFramework.assertEqualLargeInt ("Trade 2 partially fills C2 (70)", 70, #qty t2);
      TestFramework.assertEqualLargeInt ("Trade 2 maker ID is 2", 2, #maker_order_id t2)
    end;

    (* Verify remaining book depth *)
    let
      val (bestAskP, bestAskQ) = valOf (OrderBook.bestAsk (#book res))
    in
      TestFramework.assertEqualLargeInt ("Best ask price remains 100.00", pAsk, bestAskP);
      TestFramework.assertEqualLargeInt ("Best ask qty has 30 remaining (100 - 70)", 30, bestAskQ)
    end
  end);

val _ = TestFramework.runSuite ("Time-in-Force IOC, FOK, and PostOnly Tests", fn () =>
  let
    val b = OrderBook.create "MSFT"
    val pAsk = valOf (Types.priceFromString "200.00")
    val ask = Order.create { id = 1, client_id = "C1", symbol = "MSFT", side = Types.Sell, order_type = Types.Limit { price = pAsk }, time_in_force = Types.GTC, price = pAsk, qty = 50, timestamp = 10 }
    val b = OrderBook.insertOrder b ask

    (* Test IOC: Buy 100 at 200.00. Should fill 50, cancel remaining 50 *)
    val iocBuy = Order.create { id = 2, client_id = "IOC_USER", symbol = "MSFT", side = Types.Buy, order_type = Types.Limit { price = pAsk }, time_in_force = Types.IOC, price = pAsk, qty = 100, timestamp = 100 }
    val iocRes = Matcher.processOrder { book = b, order = iocBuy, policy = MatchingPolicy.Fifo, nextMatchId = nextMatchId, timestamp = 100 }
  in
    TestFramework.assertEqualInt ("IOC generated 1 trade", 1, List.length (#trades iocRes));
    TestFramework.assertEqualLargeInt ("IOC trade filled 50", 50, #qty (hd (#trades iocRes)));
    TestFramework.assert ("IOC unfilled portion cancelled", Order.isCancelled (#order iocRes));
    TestFramework.assert ("Book asks now empty", not (Option.isSome (OrderBook.bestAsk (#book iocRes))));

    (* Reset book with 40 shares *)
    let
      val b2 = OrderBook.create "MSFT"
      val b2 = OrderBook.insertOrder b2 (Order.create { id = 3, client_id = "C1", symbol = "MSFT", side = Types.Sell, order_type = Types.Limit { price = pAsk }, time_in_force = Types.GTC, price = pAsk, qty = 40, timestamp = 200 })

      (* Test FOK: Buy 50 at 200.00. Available is only 40. Must KILL with zero trades *)
      val fokBuy = Order.create { id = 4, client_id = "FOK_USER", symbol = "MSFT", side = Types.Buy, order_type = Types.Limit { price = pAsk }, time_in_force = Types.FOK, price = pAsk, qty = 50, timestamp = 210 }
      val fokRes = Matcher.processOrder { book = b2, order = fokBuy, policy = MatchingPolicy.Fifo, nextMatchId = nextMatchId, timestamp = 210 }
    in
      TestFramework.assertEqualInt ("FOK generated 0 trades", 0, List.length (#trades fokRes));
      TestFramework.assert ("FOK order is cancelled", Order.isCancelled (#order fokRes));
      TestFramework.assertEqualLargeInt ("Book asks untouched (40)", 40, #2 (valOf (OrderBook.bestAsk (#book fokRes))))
    end;

    (* Test PostOnly: crosses spread -> must be cancelled *)
    let
      val b3 = OrderBook.create "MSFT"
      val b3 = OrderBook.insertOrder b3 (Order.create { id = 5, client_id = "C1", symbol = "MSFT", side = Types.Sell, order_type = Types.Limit { price = pAsk }, time_in_force = Types.GTC, price = pAsk, qty = 100, timestamp = 300 })
      val postOnlyBuy = Order.create { id = 6, client_id = "MAKER", symbol = "MSFT", side = Types.Buy, order_type = Types.PostOnly { price = pAsk }, time_in_force = Types.GTC, price = pAsk, qty = 50, timestamp = 310 }
      val postRes = Matcher.processOrder { book = b3, order = postOnlyBuy, policy = MatchingPolicy.Fifo, nextMatchId = nextMatchId, timestamp = 310 }
    in
      TestFramework.assertEqualInt ("PostOnly generated 0 trades", 0, List.length (#trades postRes));
      TestFramework.assert ("PostOnly order is cancelled", Order.isCancelled (#order postRes))
    end
  end);

val _ = TestFramework.runSuite ("Call Auction Price Discovery Tests", fn () =>
  let
    val b = OrderBook.create "XYZ"
    val p98 = valOf (Types.priceFromString "98.00")
    val p99 = valOf (Types.priceFromString "99.00")
    val p100 = valOf (Types.priceFromString "100.00")
    val p101 = valOf (Types.priceFromString "101.00")
    val p102 = valOf (Types.priceFromString "102.00")

    (* Buyers willing to buy high *)
    val b = OrderBook.insertOrder b (Order.create { id = 1, client_id = "B1", symbol = "XYZ", side = Types.Buy, order_type = Types.Limit { price = p102 }, time_in_force = Types.GTC, price = p102, qty = 100, timestamp = 10 })
    val b = OrderBook.insertOrder b (Order.create { id = 2, client_id = "B2", symbol = "XYZ", side = Types.Buy, order_type = Types.Limit { price = p101 }, time_in_force = Types.GTC, price = p101, qty = 150, timestamp = 20 })
    val b = OrderBook.insertOrder b (Order.create { id = 3, client_id = "B3", symbol = "XYZ", side = Types.Buy, order_type = Types.Limit { price = p100 }, time_in_force = Types.GTC, price = p100, qty = 200, timestamp = 30 })

    (* Sellers willing to sell low *)
    val b = OrderBook.insertOrder b (Order.create { id = 4, client_id = "S1", symbol = "XYZ", side = Types.Sell, order_type = Types.Limit { price = p98 }, time_in_force = Types.GTC, price = p98, qty = 120, timestamp = 40 })
    val b = OrderBook.insertOrder b (Order.create { id = 5, client_id = "S2", symbol = "XYZ", side = Types.Sell, order_type = Types.Limit { price = p99 }, time_in_force = Types.GTC, price = p99, qty = 100, timestamp = 50 })
    val b = OrderBook.insertOrder b (Order.create { id = 6, client_id = "S3", symbol = "XYZ", side = Types.Sell, order_type = Types.Limit { price = p100 }, time_in_force = Types.GTC, price = p100, qty = 180, timestamp = 60 })

    val refPrice = p100
    val uncrossRes = Auction.uncross {
      book = b,
      reference_price = refPrice,
      nextMatchId = nextMatchId,
      timestamp = 500
    }
  in
    TestFramework.assertEqualLargeInt ("Auction clearing price is 100.00", p100, valOf (#clearing_price uncrossRes));
    TestFramework.assertEqualLargeInt ("Auction cleared max volume 400", 400, #cleared_volume uncrossRes);
    TestFramework.assert ("Auction generated trades", List.length (#trades uncrossRes) > 0);
    TestFramework.assert ("Residual orders remain cleanly in book", OrderBook.totalOrders (#book uncrossRes) > 0)
  end);

val _ = TestFramework.runSuite ("Call Auction Full Depth Tests", fn () =>
  let
    val low : Types.price = 10000
    val high : Types.price = 11000
    fun addLevel (side, i, b) =
      let
        val p = low + LargeInt.fromInt i
      in
        OrderBook.insertOrder b (Order.create {
          id = LargeInt.fromInt (i + 1), client_id = "LEVEL", symbol = "DEPTH",
          side = side, order_type = Types.Limit { price = p },
          time_in_force = Types.GTC, price = p, qty = 1, timestamp = 10
        })
      end
    fun deepSide side =
      List.foldl (fn (i, b) => addLevel (side, i, b))
        (OrderBook.create "DEPTH") (List.tabulate (1001, fn i => i))
    fun opposite (b, side, p) =
      OrderBook.insertOrder b (Order.create {
        id = 2000, client_id = "OPPOSITE", symbol = "DEPTH",
        side = side, order_type = Types.Limit { price = p },
        time_in_force = Types.GTC, price = p, qty = 1001, timestamp = 20
      })
    val bids = opposite (deepSide Types.Buy, Types.Sell, low)
    val asks = opposite (deepSide Types.Sell, Types.Buy, high)
    val (bidP, bidVol, bidImb) = valOf (Auction.calculateIndicativePrice bids low)
    val (askP, askVol, askImb) = valOf (Auction.calculateIndicativePrice asks high)
  in
    TestFramework.assertEqualLargeInt ("Deep bid clearing price", low, bidP);
    TestFramework.assertEqualLargeInt ("Deep bid volume includes level 1001", 1001, bidVol);
    TestFramework.assertEqualLargeInt ("Deep bid imbalance", 0, bidImb);
    TestFramework.assertEqualLargeInt ("Deep ask clearing price", high, askP);
    TestFramework.assertEqualLargeInt ("Deep ask volume includes level 1001", 1001, askVol);
    TestFramework.assertEqualLargeInt ("Deep ask imbalance", 0, askImb)
  end);


fun literalIndicativePrice (b : OrderBook.book) (refP : Types.price)
      : (Types.price * Types.qty * Types.qty) option =
      let
        (* Auction clearing uses all levels, not the market-data display cap. *)
        val allBids = OrderBook.topBids b (OrderBook.bidDepth b)
        val allAsks = OrderBook.topAsks b (OrderBook.askDepth b)
      in
        case (allBids, allAsks) of
            ([], _) => NONE
          | (_, []) => NONE
          | _ =>
              let
                (* Collect unique candidate price levels *)
                val bidPrices = List.map #1 allBids
                val askPrices = List.map #1 allAsks
                val allPrices =
                    List.foldl (fn (p, acc) => if List.exists (fn x => x = p) acc then acc else p :: acc)
                               bidPrices askPrices

                fun evalPrice candidateP =
                    let
                      (* Cumulative demand at candidateP: all bids with price >= candidateP *)
                      val cumBid =
                          List.foldl (fn ((p, q, _), acc) => if p >= candidateP then acc + q else acc) 0 allBids

                      (* Cumulative supply at candidateP: all asks with price <= candidateP *)
                      val cumAsk =
                          List.foldl (fn ((p, q, _), acc) => if p <= candidateP then acc + q else acc) 0 allAsks

                      val execVol = if cumBid < cumAsk then cumBid else cumAsk
                      val imbalance = LargeInt.abs (cumBid - cumAsk)
                      val distFromRef = LargeInt.abs (candidateP - refP)
                    in
                      (candidateP, execVol, imbalance, distFromRef)
                    end

                val candidates = List.map evalPrice allPrices
                val validCandidates = List.filter (fn (_, vol, _, _) => vol > 0) candidates
              in
                case validCandidates of
                    [] => NONE
                  | first :: rest =>
                      let
                        fun isBetter ((p1, v1, imb1, d1), (p2, v2, imb2, d2)) =
                            if v1 > v2 then true
                            else if v1 < v2 then false
                            else if imb1 < imb2 then true
                            else if imb1 > imb2 then false
                            else if d1 < d2 then true
                            else false

                        val (bestP, bestVol, bestImb, _) =
                            List.foldl (fn (c, best) => if isBetter (c, best) then c else best) first rest
                      in
                        SOME (bestP, bestVol, bestImb)
                      end
              end
      end

val _ = TestFramework.runSuite ("Call Auction Price Sweep Oracle", fn () =>
  let
    fun digit (n, 0) = n mod 3
      | digit (n, k) = digit (n div 3, k - 1)
    fun makeBook code =
        let
          fun add (i, b) =
              let
                val qty = digit (code, i)
                val p = LargeInt.fromInt (100 + (i mod 3) * 10)
                val side = if i < 3 then Types.Buy else Types.Sell
              in
                if qty = 0 then b
                else OrderBook.insertOrder b (Order.create {
                  id = LargeInt.fromInt (i + 1), client_id = "ORACLE", symbol = "TEST",
                  side = side, order_type = Types.Limit { price = p },
                  time_in_force = Types.GTC, price = p, qty = LargeInt.fromInt qty, timestamp = 1
                })
              end
        in List.foldl add (OrderBook.create "TEST") (List.tabulate (6, fn i => i)) end
    val refs = List.map LargeInt.fromInt [95, 100, 105, 110, 115, 120, 125]
    fun exact code =
        let val b = makeBook code
        in List.all (fn p => Auction.calculateIndicativePrice b p = literalIndicativePrice b p) refs end
  in
    TestFramework.assert ("5103 literal auction results, sparse depths and ties",
                          List.all exact (List.tabulate (729, fn i => i)))
  end);

val _ = TestFramework.runSuite ("Call Auction Price Sweep Measurement", fn () =>
  let
    fun bookAt n =
        let
          fun add (i, b) =
              let
                val p = LargeInt.fromInt (10000 + (i mod n) * 2 + (if i < n then 1 else 0))
                val side = if i < n then Types.Buy else Types.Sell
              in
                OrderBook.insertOrder b (Order.create {
                  id = LargeInt.fromInt (i + 1), client_id = "BENCH", symbol = "TEST",
                  side = side, order_type = Types.Limit { price = p },
                  time_in_force = Types.GTC, price = p, qty = LargeInt.fromInt (i mod 17 + 1), timestamp = 1
                })
              end
        in List.foldl add (OrderBook.create "TEST") (List.tabulate (2 * n, fn i => i)) end
    fun elapsed f =
        let
          val start = Time.now ()
          val result = f ()
          val micros = Time.toMicroseconds (Time.- (Time.now (), start))
        in (result, micros) end
    fun measure n =
        let
          val b = bookAt n
          val p = LargeInt.fromInt (10000 + n)
          fun literal () = literalIndicativePrice b p
          fun sweep () = Auction.calculateIndicativePrice b p
          val _ = TestFramework.assert ("Warm-up exact at depth " ^ Int.toString n, literal () = sweep ())
          fun trial i =
              let
                val ((lr, lt), (sr, st)) =
                    if i mod 2 = 0 then
                      let val l = elapsed literal val s = elapsed sweep in (l, s) end
                    else
                      let val s = elapsed sweep val l = elapsed literal in (l, s) end
              in
                TestFramework.assert ("Paired auction result", lr = sr);
                print ("AUCTION-MEASURE levels=" ^ Int.toString (2 * n) ^
                       " literal_us=" ^ LargeInt.toString lt ^
                       " sweep_us=" ^ LargeInt.toString st ^ "\n")
              end
        in List.app trial [0, 1, 2] end
  in List.app measure [16, 1500] end);

val _ = TestFramework.runSuite ("Call Auction Resting Order Index Invariants", fn () =>
  let
    fun add (id, side, p, q, b) =
        OrderBook.insertOrder b (Order.create {
          id = id, client_id = "FIXTURE", symbol = "BATCH",
          side = side, order_type = Types.Limit { price = p },
          time_in_force = Types.GTC, price = p, qty = q, timestamp = id
        })
    fun countDepth b =
        List.foldl (fn ((_, _, n), acc) => n + acc) 0
          (OrderBook.topBids b (OrderBook.bidDepth b) @
           OrderBook.topAsks b (OrderBook.askDepth b))
    fun uncross b = Auction.uncross {
      book = b, reference_price = 100, nextMatchId = nextMatchId, timestamp = 500
    }

    val b0 = OrderBook.create "BATCH"
    val b1 = add (1, Types.Buy, 100, 3, b0)
    val b2 = add (2, Types.Buy, 100, 5, b1)
    val b3 = add (3, Types.Sell, 100, 6, b2)
    val b4 = add (4, Types.Buy, 90, 2, b3)
    val b5 = add (5, Types.Sell, 110, 4, b4)
    val result = uncross b5
    val final = #book result
    val residual = valOf (OrderBook.findOrder final 2)
    val cancelled = OrderBook.cancelOrder final 2 600
    val fully = uncross (add (8, Types.Sell, 100, 3,
                          add (7, Types.Buy, 100, 3, b0)))
    val removedBid = OrderBook.removeBidLevel b5 100
    val removedAsk = OrderBook.removeAskLevel b5 100
  in
    TestFramework.assertEqualLargeInt ("Auction filled exact volume", 6, #cleared_volume result);
    TestFramework.assertEqualInt ("Auction residual index contains only three orders", 3, OrderBook.totalOrders final);
    TestFramework.assertEqualInt ("Auction index agrees with depth counts", countDepth final, OrderBook.totalOrders final);
    TestFramework.assert ("Filled bid not in index", not (Option.isSome (OrderBook.findOrder final 1)));
    TestFramework.assert ("Filled ask not in index", not (Option.isSome (OrderBook.findOrder final 3)));
    TestFramework.assertEqualLargeInt ("Residual order has exact leaves", 2, #leaves_qty residual);
    TestFramework.assertEqualLargeInt ("Residual order retains its cumulative fill", 3, #cum_qty residual);
    TestFramework.assert ("Unrelated levels survive", Option.isSome (OrderBook.findOrder final 4) andalso
                          Option.isSome (OrderBook.findOrder final 5));
    TestFramework.assert ("Residual cancellation succeeds", Option.isSome cancelled);
    TestFramework.assertEqualInt ("Residual cancellation leaves two orders", 2, OrderBook.totalOrders (#2 (valOf cancelled)));
    TestFramework.assertEqualInt ("Full auction leaves no ghost IDs", 0, OrderBook.totalOrders (#book fully));
    TestFramework.assertEqualInt ("Removed bid level clears both IDs", 3, OrderBook.totalOrders removedBid);
    TestFramework.assertEqualInt ("Removed ask level clears its ID", 4, OrderBook.totalOrders removedAsk);
    TestFramework.assertEqualInt ("Persistent original book unchanged", 5, OrderBook.totalOrders b5);
    TestFramework.assertEqualInt ("Missing level is a no-op", 5, OrderBook.totalOrders (OrderBook.removeAskLevel b5 999))
  end);

val _ = TestFramework.runSuite ("Call Auction Displayed Iceberg Conservation", fn () =>
  let
    fun add (b, id, side, kind, qty) =
        OrderBook.insertOrder b (Order.create {
          id = id, client_id = "DISPLAY", symbol = "BATCH",
          side = side, order_type = kind, time_in_force = Types.GTC,
          price = 100, qty = qty, timestamp = id
        })
    fun auction b = Auction.uncross {
      book = b, reference_price = 100, nextMatchId = nextMatchId, timestamp = 1000
    }
    fun chosenIds side trades =
        List.map (fn (t : Trade.trade) =>
          if side = Types.Buy then #taker_order_id t else #maker_order_id t) trades
    fun checkSide side =
        let
          val other = if side = Types.Buy then Types.Sell else Types.Buy
          val start = add (OrderBook.create "BATCH", 1, side, Types.Iceberg {price = 100, peak_qty = 3}, 10)
          val queued = add (start, 2, side, Types.Limit {price = 100}, 2)
          val first = auction (add (queued, 3, other, Types.Limit {price = 100}, 3))
          val b1 = #book first
          val restored = OrderBook.findOrder b1 1
          val second = auction (add (b1, 4, other, Types.Limit {price = 100}, 4))
          val b2 = #book second
          val finalIceberg = OrderBook.findOrder b2 1
          val suffix = if side = Types.Buy then "bid" else "ask"
        in
          TestFramework.assertEqualLargeInt ("Displayed first auction " ^ suffix, 3, #cleared_volume first);
          TestFramework.assert ("Iceberg survives exhaustion " ^ suffix, Option.isSome restored);
          TestFramework.assert ("Replenished peak and hidden remainder " ^ suffix,
            case restored of NONE => false | SOME ord =>
              #leaves_qty ord = 3 andalso #hidden_qty ord = 4 andalso #cum_qty ord = 3);
          TestFramework.assertEqualInt ("Two resting orders after first auction " ^ suffix, 2, OrderBook.totalOrders b1);
          TestFramework.assertEqualLargeInt ("Second auction exact volume " ^ suffix, 4, #cleared_volume second);
          TestFramework.assert ("Replenished slice joins the price queue tail " ^ suffix,
            chosenIds side (#trades second) = [2, 1]);
          TestFramework.assert ("Remaining visible plus hidden plus executed equals initial " ^ suffix,
            case finalIceberg of NONE => false | SOME ord =>
              #leaves_qty ord = 1 andalso #hidden_qty ord = 4 andalso #cum_qty ord = 5 andalso
              #initial_qty ord = #leaves_qty ord + #hidden_qty ord + #cum_qty ord);
          TestFramework.assertEqualInt ("Second auction leaves one real resting ID " ^ suffix, 1, OrderBook.totalOrders b2)
        end
    val b = add (OrderBook.create "BATCH", 8, Types.Buy, Types.Iceberg {price = 100, peak_qty = 3}, 10)
    val excess = add (b, 9, Types.Sell, Types.Limit {price = 100}, 7)
    val first = auction excess
    val f = #book first
  in
    checkSide Types.Buy;
    checkSide Types.Sell;
    TestFramework.assertEqualLargeInt ("Hidden quantity cannot increase current displayed clearing", 3, #cleared_volume first);
    TestFramework.assertEqualLargeInt ("Actual trade sum equals displayed clearing", 3,
      List.foldl (fn (t : Trade.trade, acc) => #qty t + acc) 0 (#trades first));
    TestFramework.assert ("Opposite residual and replenished peak both survive",
      case (OrderBook.findOrder f 8, OrderBook.findOrder f 9) of
          (SOME buy, SOME sell) => #leaves_qty buy = 3 andalso #hidden_qty buy = 4 andalso #leaves_qty sell = 4
        | _ => false)
  end);

val _ = TestFramework.reportSummary ();
