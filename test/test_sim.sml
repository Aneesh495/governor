(* test_sim.sml
 * Comprehensive test cases for Synthetic Traders, Deterministic Replay, and ExchangeSim.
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
val _ = use "src/risk/risk_limits.sig";
val _ = use "src/risk/risk_limits.sml";
val _ = use "src/risk/trader_state.sig";
val _ = use "src/risk/trader_state.sml";
val _ = use "src/risk/self_match.sig";
val _ = use "src/risk/self_match.sml";
val _ = use "src/risk/risk_engine.sig";
val _ = use "src/risk/risk_engine.sml";
val _ = use "src/marketdata/market_data_event.sig";
val _ = use "src/marketdata/market_data_event.sml";
val _ = use "src/marketdata/level1_feed.sig";
val _ = use "src/marketdata/level1_feed.sml";
val _ = use "src/marketdata/level2_feed.sig";
val _ = use "src/marketdata/level2_feed.sml";
val _ = use "src/marketdata/event_journal.sig";
val _ = use "src/marketdata/event_journal.sml";
val _ = use "src/sim/synthetic_trader.sig";
val _ = use "src/sim/synthetic_trader.sml";
val _ = use "src/sim/market_replay.sig";
val _ = use "src/sim/market_replay.sml";
val _ = use "src/sim/exchange_sim.sig";
val _ = use "src/sim/exchange_sim.sml";

val _ = TestFramework.runSuite ("Market Replay Determinism Tests", fn () =>
  let
    val p1 = valOf (Types.priceFromString "100.00")
    val p2 = valOf (Types.priceFromString "100.00")

    val ord1 = Order.create { id = 1, client_id = "SELLER", symbol = "AAPL", side = Types.Sell, order_type = Types.Limit { price = p1 }, time_in_force = Types.GTC, price = p1, qty = 100, timestamp = 100 }
    val ord2 = Order.create { id = 2, client_id = "BUYER", symbol = "AAPL", side = Types.Buy, order_type = Types.Limit { price = p2 }, time_in_force = Types.GTC, price = p2, qty = 100, timestamp = 200 }

    val initialBook = OrderBook.create "AAPL"
    val (stats, finalBook, trades) = MarketReplay.replayOrders [ord1, ord2] initialBook
  in
    TestFramework.assertEqualInt ("Replay processed 2 orders", 2, #orders_processed stats);
    TestFramework.assertEqualInt ("Replay generated 1 trade", 1, #trades_generated stats);
    TestFramework.assertEqualLargeInt ("Executed volume 100", 100, #total_volume_executed stats);
    TestFramework.assertEqualInt ("Book remaining orders is 0", 0, OrderBook.totalOrders finalBook)
  end);

val _ = TestFramework.runSuite ("ExchangeSim Multi-Participant Simulation Tests", fn () =>
  let
    val sim = ExchangeSim.create ()
    val sim = ExchangeSim.addSymbol sim "AAPL"

    (* Add Market Maker quoting around 100.00 with 0.10 half-spread *)
    val halfSpread = valOf (Types.priceFromString "0.10")
    val mm = SyntheticTrader.createMarketMaker "MM_FLOW" halfSpread 50 0.0
    val sim = ExchangeSim.registerTrader sim mm

    (* Add Noise Trader submitting orders *)
    val noise = SyntheticTrader.createNoiseTrader "RETAIL_1" 1.0 10
    val sim = ExchangeSim.registerTrader sim noise

    (* Step simulation 5 ticks *)
    val sim = ExchangeSim.step sim 100000000
    val sim = ExchangeSim.step sim 200000000
    val sim = ExchangeSim.step sim 300000000
    val sim = ExchangeSim.step sim 400000000
    val sim = ExchangeSim.step sim 500000000

    val bookOpt = ExchangeSim.getBook sim "AAPL"
  in
    TestFramework.assert ("AAPL book exists", Option.isSome bookOpt);
    let
      val book = valOf bookOpt
    in
      TestFramework.assert ("OrderBook has active quotes", OrderBook.totalOrders book > 0);
      TestFramework.assert ("Event journal recorded entries", EventJournal.size (ExchangeSim.getJournal sim) > 0)
    end
  end);

val _ = TestFramework.runSuite ("Simulation Commitment Lifecycle", fn () =>
  let
    val scale = Types.priceScale
    val initial = ExchangeSim.addSymbol (ExchangeSim.create ()) "FIXTURE"
    fun order id client side kind tif price qty = Order.create {
        id = id, client_id = client, symbol = "FIXTURE", side = side,
        order_type = kind, time_in_force = tif, price = price, qty = qty,
        timestamp = 100 }
    fun submit sim ord = Result.unwrap (ExchangeSim.submitOrder sim ord)
    fun exposure sim client = TraderState.openExposure
        (valOf (ExchangeSim.getRiskState sim client))
    fun pos sim client = TraderState.getPosition
        (valOf (ExchangeSim.getRiskState sim client)) "FIXTURE"
    val ask = order 1 "SELLER" Types.Sell (Types.Limit {price = 2 * scale})
      Types.GTC (2 * scale) 3
    val (first, _) = submit initial ask
    val buy = order 2 "BUYER" Types.Buy (Types.Limit {price = 3 * scale})
      Types.GTC (3 * scale) 5
    val (second, trades) = submit first buy
    val crossing = order 3 "OTHER" Types.Sell (Types.PostOnly {price = scale})
      Types.GTC scale 1
    val (third, rejectedTrades) = submit second crossing
    val ioc = order 4 "IOC" Types.Buy (Types.Limit {price = scale})
      Types.IOC scale 4
    val (fourth, iocTrades) = submit third ioc
    val fok = order 5 "FOK" Types.Buy (Types.Limit {price = scale})
      Types.FOK scale 4
    val (fifth, fokTrades) = submit fourth fok
    val market = order 6 "MARKET" Types.Buy Types.Market Types.IOC 0 4
    val (sixth, marketTrades) = submit fifth market
    val finishingSell = order 7 "SELLER" Types.Sell (Types.Limit {price = 3 * scale})
      Types.GTC (3 * scale) 2
    val (last, finalTrades) = submit sixth finishingSell
  in
    TestFramework.assertEqualLargeInt ("Initial maker reservation", 6, exposure first "SELLER");
    TestFramework.assertEqualInt ("Partial fill creates one execution", 1, List.length trades);
    TestFramework.assertEqualLargeInt ("Buyer remaining exposure uses original price", 6, exposure second "BUYER");
    TestFramework.assertEqualLargeInt ("Filled maker reservation released", 0, exposure second "SELLER");
    TestFramework.assertEqualLargeInt ("Buyer settled quantity", 3, pos second "BUYER");
    TestFramework.assertEqualLargeInt ("Seller settled quantity", ~3, pos second "SELLER");
    TestFramework.assertEqualLargeInt ("Earlier snapshot still has maker commitment", 6, exposure first "SELLER");
    TestFramework.assertEqualInt ("Post-only cancelled without fill", 0, List.length rejectedTrades);
    TestFramework.assertEqualLargeInt ("Post-only rejection releases commitment", 0, exposure third "OTHER");
    TestFramework.assertEqualInt ("IOC unfilled", 0, List.length iocTrades);
    TestFramework.assertEqualLargeInt ("IOC residual released", 0, exposure fourth "IOC");
    TestFramework.assertEqualInt ("FOK unfilled", 0, List.length fokTrades);
    TestFramework.assertEqualLargeInt ("FOK residual released", 0, exposure fifth "FOK");
    TestFramework.assertEqualInt ("Unpriced market unfilled", 0, List.length marketTrades);
    TestFramework.assertEqualLargeInt ("Market residual released", 0, exposure sixth "MARKET");
    TestFramework.assertEqualInt ("Original remaining buyer matches", 1, List.length finalTrades);
    TestFramework.assertEqualLargeInt ("Buyer commitment exhausted", 0, exposure last "BUYER");
    TestFramework.assertEqualLargeInt ("Buyer total settled quantity", 5, pos last "BUYER");
    TestFramework.assertEqualLargeInt ("Seller total settled quantity", ~5, pos last "SELLER");
    TestFramework.assertEqualInt ("No resting orders remain", 0,
      OrderBook.totalOrders (valOf (ExchangeSim.getBook last "FIXTURE")))
  end);

val _ = TestFramework.runSuite ("Synthetic Iceberg Cancellation", fn () =>
  let
    val p = Types.priceScale
    val empty = ExchangeSim.addSymbol (ExchangeSim.create ()) "ICE"
    val initial = ExchangeSim.addSymbol empty "OTHER"
    fun order id client symbol side kind price qty = Order.create {
      id = id, client_id = client, symbol = symbol, side = side, order_type = kind,
      time_in_force = Types.GTC, price = price, qty = qty, timestamp = 100 }
    fun submit sim ord = Result.unwrap (ExchangeSim.submitOrder sim ord)
    fun exposure sim client = TraderState.openExposure
      (valOf (ExchangeSim.getRiskState sim client))
    fun pos sim client = TraderState.getPosition
      (valOf (ExchangeSim.getRiskState sim client)) "ICE"
    fun cancel sim client sym id = ExchangeSim.cancelOrder sim {
      symbol = sym, order_id = id, client_id = client, timestamp = 200 }
    val ice = order 42 "SELLER" "ICE" Types.Sell
      (Types.Iceberg {price = 2*p, peak_qty = 3}) (2*p) 10
    val (first, _) = submit initial ice
    val other = order 42 "SELLER" "OTHER" Types.Sell
      (Types.Limit {price = p}) p 4
    val (second, _) = submit first other
    val buy = order 43 "BUYER" "ICE" Types.Buy
      (Types.Limit {price = 3*p}) (3*p) 5
    val (filled, trades) = submit second buy
    val book = valOf (ExchangeSim.getBook filled "ICE")
    val maker = valOf (OrderBook.findOrder book 42)
    val journalBefore = EventJournal.size (ExchangeSim.getJournal filled)
    val tradeCountBefore = ExchangeSim.totalTrades filled
    val volumeBefore = ExchangeSim.totalVolume filled
    val wrong = cancel filled "BUYER" "ICE" 42
    val missing = cancel filled "SELLER" "ICE" 99
    val wrongSymbol = cancel filled "SELLER" "ABSENT" 42
    val unchangedJournal = EventJournal.size (ExchangeSim.getJournal filled) = journalBefore
    val cancelled = Result.unwrap (cancel filled "SELLER" "ICE" 42)
    val again = cancel cancelled "SELLER" "ICE" 42
    val finalBook = valOf (ExchangeSim.getBook cancelled "ICE")
    val latest = EventJournal.latest (ExchangeSim.getJournal cancelled)
  in
    TestFramework.assertEqualLargeInt ("Initial iceberg includes hidden quantity", 20,
      exposure first "SELLER");
    TestFramework.assertEqualInt ("Replenished maker generates two executions", 2, List.length trades);
    TestFramework.assertEqualLargeInt ("Iceberg retains five exact remaining units", 5,
      #leaves_qty maker + #hidden_qty maker);
    TestFramework.assertEqualLargeInt ("Iceberg remains partially hidden after replenishment", 4,
      #hidden_qty maker);
    TestFramework.assertEqualLargeInt ("Two-symbol remaining commitment after partial fill", 14,
      exposure filled "SELLER");
    TestFramework.assert ("Wrong client cancellation rejected", Result.isErr wrong);
    TestFramework.assert ("Missing order cancellation rejected", Result.isErr missing);
    TestFramework.assert ("Unknown symbol cancellation rejected", Result.isErr wrongSymbol);
    TestFramework.assert ("Rejected cancellations leave journal unchanged", unchangedJournal);
    TestFramework.assert ("Cancellation removes resting iceberg identity",
      not (Option.isSome (OrderBook.findOrder finalBook 42)));
    TestFramework.assert ("Earlier persistent book remains unchanged",
      Option.isSome (OrderBook.findOrder book 42));
    TestFramework.assertEqualLargeInt ("Cancellation releases only exact hidden and visible residual", 4,
      exposure cancelled "SELLER");
    TestFramework.assert ("Other symbol keeps same order ID",
      Option.isSome (OrderBook.findOrder (valOf (ExchangeSim.getBook cancelled "OTHER")) 42));
    TestFramework.assertEqualLargeInt ("Cancellation does not reverse settled position", ~5,
      pos cancelled "SELLER");
    TestFramework.assertEqualLargeInt ("Buyer position is unchanged", 5, pos cancelled "BUYER");
    TestFramework.assert ("Repeated cancel is rejected", Result.isErr again);
    TestFramework.assertEqualInt ("Exactly one cancellation event was appended", journalBefore + 1,
      EventJournal.size (ExchangeSim.getJournal cancelled));
    TestFramework.assert ("Journal records exact cancelled identity",
      case latest of SOME (MarketDataEvent.OrderCancelled {symbol, order_id, ...}) =>
        symbol = "ICE" andalso order_id = 42 | _ => false);
    TestFramework.assertEqualInt ("No synthetic execution created by cancellation",
      tradeCountBefore, ExchangeSim.totalTrades cancelled);
    TestFramework.assertEqualLargeInt ("No volume change from cancellation",
      volumeBefore, ExchangeSim.totalVolume cancelled);
    TestFramework.assert ("Top-of-book ask removed",
      case Level1Feed.getBBO (ExchangeSim.getL1Feed cancelled) "ICE" of
          SOME bbo => #ask_price bbo = NONE | NONE => false)
  end);

val _ = TestFramework.reportSummary ();
