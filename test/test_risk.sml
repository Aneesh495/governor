(* test_risk.sml
 * Comprehensive test cases for Pre-Trade Risk Gateway controls.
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
val _ = use "src/risk/risk_limits.sig";
val _ = use "src/risk/risk_limits.sml";
val _ = use "src/risk/trader_state.sig";
val _ = use "src/risk/trader_state.sml";
val _ = use "src/risk/self_match.sig";
val _ = use "src/risk/self_match.sml";
val _ = use "src/risk/risk_engine.sig";
val _ = use "src/risk/risk_engine.sml";

val _ = TestFramework.runSuite ("Trader State Position and Cash Accounting", fn () =>
  let
    val s = TraderState.create "FIRM_A" 1000000
    val p = valOf (Types.priceFromString "100.00")
    val s1 = TraderState.updatePositionOnTrade s "AAPL" Types.Buy 100 p
  in
    TestFramework.assertEqualLargeInt ("Position after buy 100", 100, TraderState.getPosition s1 "AAPL");
    TestFramework.assertEqualLargeInt ("Cash after buy (1,000,000 - 10,000)", 990000, TraderState.cashBalance s1);
    let
      val s2 = TraderState.updatePositionOnTrade s1 "AAPL" Types.Sell 40 p
    in
      TestFramework.assertEqualLargeInt ("Position after partial sell (100 - 40)", 60, TraderState.getPosition s2 "AAPL");
      TestFramework.assertEqualLargeInt ("Cash after sell (990,000 + 4,000)", 994000, TraderState.cashBalance s2)
    end
  end);

val _ = TestFramework.runSuite ("Rate Limiter Sliding Window Tests", fn () =>
  let
    val s = TraderState.create "ALGO_BOT" 5000000
    val t0 = 1000000000000 : Types.timestamp_ns
    val s = TraderState.recordMessage s t0
    val s = TraderState.recordMessage s (t0 + 100000000)
    val s = TraderState.recordMessage s (t0 + 200000000)
  in
    TestFramework.assertEqualInt ("Rate at t0+200ms is 3", 3, TraderState.messageRateInLastSecond s (t0 + 200000000));
    TestFramework.assertEqualInt ("Rate at t0+1.5s drops old messages", 0, TraderState.messageRateInLastSecond s (t0 + 1500000000))
  end);

val _ = TestFramework.runSuite ("Pre-Trade Risk Gateway Limits Enforcement", fn () =>
  let
    val eng = RiskEngine.create ()
    val lim = RiskLimits.create {
      client_id = "TRADER_1",
      max_order_qty = 500,
      max_order_notional = 50000,
      price_collar_pct = 0.05,
      max_long_position = 1000,
      max_short_position = 1000,
      max_gross_exposure = 200000,
      max_orders_per_second = 5,
      smp_mode = Types.CancelNewest
    }
    val eng = RiskEngine.registerClient eng "TRADER_1" lim 1000000
    val b = OrderBook.create "SPY"
    val p = valOf (Types.priceFromString "100.00")

    (* Order exceeding max quantity *)
    val badQtyOrd = Order.create { id = 1, client_id = "TRADER_1", symbol = "SPY", side = Types.Buy, order_type = Types.Limit { price = p }, time_in_force = Types.GTC, price = p, qty = 600, timestamp = 100 }
    val res1 = RiskEngine.validateOrder { engine = eng, book = b, order = badQtyOrd, timestamp = 100 }

    (* Valid order within limits *)
    val goodOrd = Order.create { id = 2, client_id = "TRADER_1", symbol = "SPY", side = Types.Buy, order_type = Types.Limit { price = p }, time_in_force = Types.GTC, price = p, qty = 100, timestamp = 100 }
    val res2 = RiskEngine.validateOrder { engine = eng, book = b, order = goodOrd, timestamp = 100 }
  in
    TestFramework.assert ("Bad qty rejected", Result.isErr res1);
    TestFramework.assert ("Good order accepted", Result.isOk res2)
  end);

val _ = TestFramework.runSuite ("Self-Match Prevention (SMP) Tests", fn () =>
  let
    val b = OrderBook.create "NVDA"
    val p = valOf (Types.priceFromString "120.00")
    val restingAsk = Order.create { id = 10, client_id = "MM_1", symbol = "NVDA", side = Types.Sell, order_type = Types.Limit { price = p }, time_in_force = Types.GTC, price = p, qty = 100, timestamp = 50 }
    val b = OrderBook.insertOrder b restingAsk

    (* Same client sends crossing buy order *)
    val incomingBuy = Order.create { id = 11, client_id = "MM_1", symbol = "NVDA", side = Types.Buy, order_type = Types.Limit { price = p }, time_in_force = Types.GTC, price = p, qty = 100, timestamp = 60 }
    val smpAction = SelfMatch.evaluateSMP { book = b, order = incomingBuy, mode = Types.CancelNewest }
  in
    case smpAction of
        SelfMatch.CancelIncoming _ => TestFramework.assert ("SMP CancelNewest caught self match", true)
      | _ => TestFramework.assert ("SMP CancelNewest failed to catch self match", false)
  end);

val _ = TestFramework.runSuite ("Full Commitment Admission", fn () =>
  let
    val client = "SYNTHETIC"
    val b = OrderBook.create "FIXTURE"
    fun engine qty notional pos =
        RiskEngine.registerClient (RiskEngine.create ()) client
          (RiskLimits.create {
            client_id = client, max_order_qty = qty,
            max_order_notional = notional, price_collar_pct = 0.05,
            max_long_position = pos, max_short_position = pos,
            max_gross_exposure = 1000000, max_orders_per_second = 100,
            smp_mode = Types.CancelNewest
          }) 1000000
    fun order side kind p q =
        Order.create { id = 1, client_id = client, symbol = "FIXTURE",
          side = side, order_type = kind, time_in_force = Types.GTC,
          price = p, qty = q, timestamp = 100 }
    fun check eng ord = RiskEngine.validateOrder {
        engine = eng, book = b, order = ord, timestamp = 100 }
    val p = Types.priceScale
    fun ice side q peak = order side (Types.Iceberg {price = p, peak_qty = peak}) p q
    fun limit price q = order Types.Buy (Types.Limit {price = price}) price q
    val eng = engine 100 100 100
  in
    TestFramework.assert ("Hidden quantity crosses quantity cap",
      Result.isErr (check (engine 10 100 100) (ice Types.Buy 11 2)));
    TestFramework.assert ("Hidden quantity crosses exact notional cap",
      Result.isErr (check (engine 100 10 100) (ice Types.Buy 11 2)));
    TestFramework.assert ("Hidden buy quantity crosses long position cap",
      Result.isErr (check (engine 100 100 10) (ice Types.Buy 11 2)));
    TestFramework.assert ("Hidden sell quantity crosses short position cap",
      Result.isErr (check (engine 100 100 10) (ice Types.Sell 11 2)));
    TestFramework.assert ("Exactly at all three caps is accepted",
      Result.isOk (check (engine 10 10 10) (ice Types.Buy 10 2)));
    TestFramework.assert ("Fixed point notional above cap by one tick",
      Result.isErr (check (engine 100 10 100) (limit (10 * p + 1) 1)));
    TestFramework.assert ("Exact fixed point notional cap is accepted",
      Result.isOk (check (engine 100 10 100) (limit (10 * p) 1)));
    TestFramework.assert ("Zero quantity rejected", Result.isErr (check eng (limit p 0)));
    TestFramework.assert ("Negative quantity rejected", Result.isErr (check eng (limit p ~1)));
    TestFramework.assert ("Zero priced limit rejected", Result.isErr (check eng (limit 0 1)));
    TestFramework.assert ("Negative price rejected", Result.isErr (check eng (limit (~p) 1)));
    TestFramework.assert ("Zero visible iceberg peak rejected",
      Result.isErr (check eng (ice Types.Buy 10 0)));
    TestFramework.assert ("Cancelled order rejected",
      Result.isErr (check eng (Order.cancel (limit p 1) 100)));
    TestFramework.assert ("Accepted iceberg accounts for total quantity",
      case check eng (ice Types.Buy 10 2) of
          Result.Err _ => false
        | Result.Ok updated =>
            TraderState.openExposure (valOf (RiskEngine.getTraderState updated client)) = 10);
    TestFramework.assert ("Existing unpriced market representation unchanged",
      Result.isOk (check eng (order Types.Buy Types.Market 0 1)));
    TestFramework.assertEqualLargeInt ("Rejected candidate does not mutate old state",
      0, TraderState.openExposure (valOf (RiskEngine.getTraderState eng client)))
  end);

val _ = TestFramework.runSuite ("Outstanding Commitment Limits", fn () =>
  let
    val scale = Types.priceScale
    fun limits id pos gross = RiskLimits.create {
        client_id = id, max_order_qty = 100, max_order_notional = 1000,
        price_collar_pct = 0.05, max_long_position = pos, max_short_position = pos,
        max_gross_exposure = gross, max_orders_per_second = 1000,
        smp_mode = Types.CancelNewest }
    fun make id symbol side qty p oid = Order.create {
        id = oid, client_id = id, symbol = symbol, side = side,
        order_type = Types.Limit {price = p}, time_in_force = Types.GTC,
        price = p, qty = qty, timestamp = 100 }
    fun check eng (ord : Order.order) = RiskEngine.validateOrder {
        engine = eng, book = OrderBook.create (#symbol ord), order = ord, timestamp = 100 }
    fun accepted eng ord = Result.unwrap (check eng ord)
    val empty = RiskEngine.registerClient (RiskEngine.create ()) "A" (limits "A" 10 100) 10000
    val base = RiskEngine.registerClient empty "B" (limits "B" 10 100) 10000
    val buy = accepted base (make "A" "X" Types.Buy 6 scale 1)
    val sell = accepted base (make "A" "X" Types.Sell 6 scale 2)
    val both = accepted buy (make "A" "X" Types.Sell 6 scale 2)
    val grossBase = RiskEngine.registerClient (RiskEngine.create ()) "A" (limits "A" 100 10) 10000
    val gross = accepted grossBase (make "A" "X" Types.Buy 1 (5 * scale + 1) 1)
  in
    TestFramework.assert ("Aggregate long bound rejects 6 plus 5",
      Result.isErr (check buy (make "A" "X" Types.Buy 5 scale 3)));
    TestFramework.assert ("Aggregate short bound rejects 6 plus 5",
      Result.isErr (check sell (make "A" "X" Types.Sell 5 scale 3)));
    TestFramework.assert ("Opposite orders do not hide worst-case long",
      Result.isErr (check both (make "A" "X" Types.Buy 5 scale 3)));
    TestFramework.assert ("Opposite orders do not hide worst-case short",
      Result.isErr (check both (make "A" "X" Types.Sell 5 scale 3)));
    TestFramework.assert ("Exact directional boundary accepted",
      Result.isOk (check both (make "A" "X" Types.Buy 4 scale 3)));
    TestFramework.assert ("Symbol positions remain independent",
      Result.isOk (check buy (make "A" "Y" Types.Buy 6 scale 1)));
    TestFramework.assert ("Other client position remains independent",
      Result.isOk (check buy (make "B" "X" Types.Buy 6 scale 3)));
    TestFramework.assert ("Resting symbol and ID cannot be reused by another client",
      Result.isErr (check buy (make "B" "X" Types.Buy 1 scale 1)));
    TestFramework.assert ("Cross-symbol exact cap rejects one scaled tick excess",
      Result.isErr (check gross (make "A" "Y" Types.Sell 1 (5 * scale) 2)));
    TestFramework.assert ("Cross-symbol exact cap accepts equality",
      Result.isOk (check gross (make "A" "Y" Types.Sell 1 (5 * scale - 1) 2)));
    TestFramework.assertEqualLargeInt ("Earlier immutable snapshot has no reservations",
      0, TraderState.openExposure (valOf (RiskEngine.getTraderState base "A")))
  end);

val _ = TestFramework.runSuite ("Independent Bounded Fill-Subset Oracle", fn () =>
  let
    val scale = Types.priceScale
    val client = "ORACLE"
    val symbol = "X"
    val book = OrderBook.create symbol
    val limits = RiskLimits.create {
      client_id = client, max_order_qty = 10, max_order_notional = 100,
      price_collar_pct = 0.05, max_long_position = 4, max_short_position = 4,
      max_gross_exposure = 8, max_orders_per_second = 1000,
      smp_mode = Types.CancelNewest }
    val base = RiskEngine.registerClient (RiskEngine.create ()) client limits 1000
    val choices : (Types.side * Types.qty * Types.price) list =
      [(Types.Buy, 1, scale), (Types.Buy, 2, scale div 2),
       (Types.Buy, 3, scale + scale div 2),
       (Types.Sell, 1, scale), (Types.Sell, 2, scale div 2),
       (Types.Sell, 3, scale + scale div 2)]
    fun signed (Types.Buy, qty, _) = qty
      | signed (Types.Sell, qty, _) = ~qty
    fun subsets [] = [0]
      | subsets (order :: rest) =
          let val prior = subsets rest
          in prior @ List.map (fn p => p + signed order) prior end
    fun allowed orders =
        List.all (fn p => p >= ~4 andalso p <= 4) (subsets orders)
        andalso List.foldl (fn ((_, qty, price), amount) => amount + qty * price)
          0 orders <= 8 * scale
    val checked = ref 0
    val mismatches = ref 0
    fun checkSequence seq =
      let
        fun run ([], _, _, _) = ()
          | run ((item as (side, qty, price)) :: rest, eng, accepted, oid) =
              let
                val proposed = item :: accepted
                val ord = Order.create {
                  id = oid, client_id = client, symbol = symbol, side = side,
                  order_type = Types.Limit {price = price}, time_in_force = Types.GTC,
                  price = price, qty = qty, timestamp = 100 }
                val expected = allowed proposed
                val result = RiskEngine.validateOrder {
                  engine = eng, book = book, order = ord, timestamp = 100 }
                val () = checked := !checked + 1
                val () = if expected = Result.isOk result then ()
                         else mismatches := !mismatches + 1
              in
                case result of
                    Result.Ok next => run (rest, next, proposed, oid + 1)
                  | Result.Err _ => run (rest, eng, accepted, oid + 1)
              end
      in
        run (seq, base, [], 1)
      end
    fun enumerate 0 prefix = checkSequence prefix
      | enumerate n prefix = List.app (fn x => enumerate (n-1) (x :: prefix)) choices
    val () = enumerate 4 []
  in
    TestFramework.assertEqualInt ("Literal subset admission comparisons", 5184, !checked);
    TestFramework.assertEqualInt ("No independent subset oracle mismatches", 0, !mismatches)
  end);

val _ = TestFramework.runSuite ("Synthetic Execution Identity", fn () =>
  let
    val p = Types.priceScale
    val book = OrderBook.create "X"
    fun order id client side price = Order.create {
      id = id, client_id = client, symbol = "X", side = side,
      order_type = Types.Limit {price = price}, time_in_force = Types.GTC,
      price = price, qty = 10, timestamp = 100 }
    fun admit eng ord = Result.unwrap (RiskEngine.validateOrder {
      engine = eng, book = book, order = ord, timestamp = 100 })
    val admitted = admit (admit (RiskEngine.create ())
      (order 1 "MAKER" Types.Sell p)) (order 2 "TAKER" Types.Buy (3*p))
    fun trade id maker taker side qty price stamp = Trade.create {
      match_id = id, symbol = "X", price = price, qty = qty,
      maker_order_id = 1, taker_order_id = 2, maker_client_id = maker,
      taker_client_id = taker, aggressor_side = side, timestamp = stamp }
    val original = trade 7 "MAKER" "TAKER" Types.Buy 2 (2*p) 101
    val after = RiskEngine.recordTradeExecution admitted original
    fun state eng client = valOf (RiskEngine.getTraderState eng client)
    fun snapshot eng = List.map (fn client =>
      let val s = state eng client in
        (TraderState.getPosition s "X", TraderState.cashBalance s,
         TraderState.openExposure s)
      end) ["MAKER", "TAKER"]
    val expected = snapshot after
    fun unchanged label t = TestFramework.assert (label,
      snapshot (RiskEngine.recordTradeExecution after t) = expected)
  in
    TestFramework.assertEqualLargeInt ("First identity settles maker once", ~2,
      TraderState.getPosition (state after "MAKER") "X");
    TestFramework.assertEqualLargeInt ("First identity settles taker once", 2,
      TraderState.getPosition (state after "TAKER") "X");
    unchanged "Identical execution replay does not consume residual" original;
    TestFramework.assert ("Checked replay is explicit",
      case RiskEngine.checkTradeExecution after original of
          RiskEngine.Replayed _ => true | _ => false);
    TestFramework.assert ("Checked conflict is explicit",
      case RiskEngine.checkTradeExecution after
        (trade 7 "MAKER" "TAKER" Types.Buy 3 (2*p) 101) of
          RiskEngine.Rejected _ => true | _ => false);
    unchanged "Conflicting quantity under same identity is rejected"
      (trade 7 "MAKER" "TAKER" Types.Buy 3 (2*p) 101);
    unchanged "Conflicting timestamp under same identity is rejected"
      (trade 7 "MAKER" "TAKER" Types.Buy 2 (2*p) 102);
    unchanged "Wrong maker owner is rejected"
      (trade 8 "OTHER" "TAKER" Types.Buy 2 (2*p) 101);
    unchanged "Wrong aggressor side is rejected"
      (trade 8 "MAKER" "TAKER" Types.Sell 2 (2*p) 101);
    unchanged "Oversized fill is rejected"
      (trade 8 "MAKER" "TAKER" Types.Buy 9 (2*p) 101);
    unchanged "Zero fill is rejected"
      (trade 8 "MAKER" "TAKER" Types.Buy 0 (2*p) 101);
    unchanged "Price below maker commitment is rejected"
      (trade 8 "MAKER" "TAKER" Types.Buy 2 (p-1) 101);
    unchanged "Price above taker commitment is rejected"
      (trade 8 "MAKER" "TAKER" Types.Buy 2 (3*p+1) 101);
    let val next = RiskEngine.recordTradeExecution after
      (trade 8 "MAKER" "TAKER" Types.Buy 3 (2*p) 102)
    in
      TestFramework.assertEqualLargeInt ("Distinct valid match still settles", 5,
        TraderState.getPosition (state next "TAKER") "X");
      TestFramework.assert ("Original settled snapshot is unchanged", snapshot after = expected);
      let
        val done = RiskEngine.recordTradeExecution next
          (trade 9 "MAKER" "TAKER" Types.Buy 5 (2*p) 103)
      in
        TestFramework.assertEqualLargeInt ("Terminal match consumes entire remaining reservation", 0,
          TraderState.openExposure (state done "TAKER"));
        TestFramework.assert ("Completed execution remains explicitly replayable",
          case RiskEngine.checkTradeExecution done original of
              RiskEngine.Replayed _ => true | _ => false)
      end;
      TestFramework.assertEqualLargeInt ("Unsettled input snapshot unchanged", 0,
        TraderState.getPosition (state admitted "TAKER") "X")
    end
  end);

val _ = TestFramework.reportSummary ();
