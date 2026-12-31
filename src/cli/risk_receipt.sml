(* Fixed offline fixture exercising the native reservation and execution APIs.
 * No external inputs, transport, credentials, market data or funds. *)

structure RiskReceipt =
struct
  fun number (n : LargeInt.int) =
      if n < 0 then "-" ^ LargeInt.toString (~n) else LargeInt.toString n

  fun integer n = Int.toString n
  fun boolean b = if b then "true" else "false"
  fun quoted s = "\"" ^ s ^ "\""
  fun field (k, v) = quoted k ^ ":" ^ v
  fun object fields = "{" ^ String.concatWith "," (List.map field fields) ^ "}"
  fun array values = "[" ^ String.concatWith "," values ^ "]"

  val scale = Types.priceScale

  fun makeOrder id client symbol side kind price qty : Order.order =
      Order.create {
        id = id, client_id = client, symbol = symbol, side = side,
        order_type = kind, time_in_force = Types.GTC, price = price,
        qty = qty, timestamp = 100
      }

  fun limitOrder id client symbol side price qty =
      makeOrder id client symbol side (Types.Limit {price = price}) price qty

  fun riskState eng client = valOf (RiskEngine.getTraderState eng client)
  fun simState sim client = valOf (ExchangeSim.getRiskState sim client)
  fun exposure state = number (TraderState.openExposure state)
  fun pos state symbol = number (TraderState.getPosition state symbol)
  fun cash state = number (TraderState.cashBalance state)

  fun tradeJSON (t : Trade.trade) = object [
      ("match_id", number (#match_id t)), ("symbol", quoted (#symbol t)),
      ("maker_order_id", number (#maker_order_id t)),
      ("taker_order_id", number (#taker_order_id t)),
      ("qty", number (#qty t)), ("price_scaled", number (#price t)),
      ("timestamp_ns", number (#timestamp t))
    ]

  fun eventJSON ev =
      let
        val common = [
          ("sequence", number (MarketDataEvent.sequenceNumber ev)),
          ("symbol", quoted (MarketDataEvent.symbol ev)),
          ("timestamp_ns", number (MarketDataEvent.timestamp ev))
        ]
        val details = case ev of
            MarketDataEvent.OrderAdded {order_id, qty, ...} =>
              [("kind", quoted "added"), ("order_id", number order_id), ("qty", number qty)]
          | MarketDataEvent.OrderExecuted {match_id, maker_order_id, taker_order_id, qty, ...} =>
              [("kind", quoted "executed"), ("match_id", number match_id),
               ("maker_order_id", number maker_order_id), ("taker_order_id", number taker_order_id),
               ("qty", number qty)]
          | MarketDataEvent.OrderCancelled {order_id, ...} =>
              [("kind", quoted "cancelled"), ("order_id", number order_id)]
          | _ => raise Fail "unexpected event in offline risk receipt"
      in object (common @ details) end

  fun admissionReceipt () =
      let
        val client = "ADMISSION"
        val symbol = "FIXTURE"
        val lim = RiskLimits.create {
          client_id = client, max_order_qty = 10, max_order_notional = 100,
          price_collar_pct = 0.05, max_long_position = 10, max_short_position = 10,
          max_gross_exposure = 100, max_orders_per_second = 100, smp_mode = Types.CancelNewest
        }
        val base = RiskEngine.registerClient (RiskEngine.create ()) client lim 1000
        val book = OrderBook.create symbol
        fun admit eng id qty = RiskEngine.validateOrder {
          engine = eng, book = book,
          order = limitOrder id client symbol Types.Buy scale qty, timestamp = 100 }
        val first = Result.unwrap (admit base 1 6)
        val rejected = admit first 2 5
        val boundary = Result.unwrap (admit first 3 4)
      in
        object [
          ("first_open", exposure (riskState first client)),
          ("aggregate_rejected", boolean (Result.isErr rejected)),
          ("earlier_snapshot_open", exposure (riskState first client)),
          ("boundary_open", exposure (riskState boundary client))
        ]
      end

  fun executionReceipt (maker : Order.order) (taker : Order.order) (trade : Trade.trade) =
      let
        val book = OrderBook.create (#symbol maker)
        fun admit eng ord = Result.unwrap (RiskEngine.validateOrder {
          engine = eng, book = book, order = ord, timestamp = 100 })
        val beforeExecution = admit (admit (RiskEngine.create ()) maker) taker
        val executed = case RiskEngine.checkTradeExecution beforeExecution trade of
            RiskEngine.Executed state => state
          | _ => raise Fail "first synthetic match not accepted"
        val replayed = RiskEngine.checkTradeExecution executed trade
        val conflicting = Trade.create {
          match_id = #match_id trade, symbol = #symbol trade,
          price = #price trade, qty = #qty trade,
          maker_order_id = #maker_order_id trade, taker_order_id = #taker_order_id trade,
          maker_client_id = #maker_client_id trade, taker_client_id = #taker_client_id trade,
          aggressor_side = #aggressor_side trade, timestamp = #timestamp trade + 1
        }
        val conflict = RiskEngine.checkTradeExecution executed conflicting
        val replayPosition = case replayed of
            RiskEngine.Replayed state => pos (riskState state (#client_id taker)) (#symbol taker)
          | _ => raise Fail "synthetic replay was not recognized"
      in
        object [
          ("first_match_id", number (#match_id trade)),
          ("initial_position", pos (riskState beforeExecution (#client_id taker)) (#symbol taker)),
          ("settled_position", pos (riskState executed (#client_id taker)) (#symbol taker)),
          ("replay_position", replayPosition),
          ("conflicting_identity_rejected", boolean (case conflict of RiskEngine.Rejected _ => true | _ => false)),
          ("settled_open", exposure (riskState executed (#client_id taker)))
        ]
      end

  fun render () =
      let
        val ice = "FIXTURE-A"
        val other = "FIXTURE-B"
        val initial = ExchangeSim.addSymbol (ExchangeSim.addSymbol (ExchangeSim.create ()) ice) other
        val maker = makeOrder 42 "SELLER" ice Types.Sell
          (Types.Iceberg {price = 2 * scale, peak_qty = 3}) (2 * scale) 10
        val (first, _) = Result.unwrap (ExchangeSim.submitOrder initial maker)
        val sibling = limitOrder 42 "SELLER" other Types.Sell scale 4
        val (second, _) = Result.unwrap (ExchangeSim.submitOrder first sibling)
        val taker = limitOrder 43 "BUYER" ice Types.Buy (3 * scale) 5
        val (filled, trades) = Result.unwrap (ExchangeSim.submitOrder second taker)
        val book = valOf (ExchangeSim.getBook filled ice)
        val resting = valOf (OrderBook.findOrder book 42)
        fun cancel sim client = ExchangeSim.cancelOrder sim {
          symbol = ice, order_id = 42, client_id = client, timestamp = 200 }
        val journalBefore = EventJournal.size (ExchangeSim.getJournal filled)
        val wrong = cancel filled "BUYER"
        val journalAfterWrong = EventJournal.size (ExchangeSim.getJournal filled)
        val cancelled = Result.unwrap (cancel filled "SELLER")
        val duplicate = cancel cancelled "SELLER"
        val currentBook = valOf (ExchangeSim.getBook cancelled ice)
        val otherBook = valOf (ExchangeSim.getBook cancelled other)
        val sellerBefore = simState filled "SELLER"
        val sellerAfter = simState cancelled "SELLER"
        val buyerAfter = simState cancelled "BUYER"
      in
        object [
          ("schema", "1"),
          ("scope", quoted "offline_synthetic_only"),
          ("price_scale", number scale),
          ("admission", admissionReceipt ()),
          ("execution_identity", executionReceipt maker taker (hd trades)),
          ("lifecycle", object [
            ("initial_open", exposure (simState first "SELLER")),
            ("two_symbol_open", exposure (simState second "SELLER")),
            ("remaining_open_before_cancel", exposure sellerBefore),
            ("remaining_visible", number (#leaves_qty resting)),
            ("remaining_hidden", number (#hidden_qty resting)),
            ("wrong_owner_rejected", boolean (Result.isErr wrong)),
            ("repeated_cancel_rejected", boolean (Result.isErr duplicate)),
            ("journal_before_cancel", integer journalBefore),
            ("journal_after_wrong_owner", integer journalAfterWrong),
            ("remaining_open_after_cancel", exposure sellerAfter),
            ("seller_position_before_cancel", pos sellerBefore ice),
            ("seller_position_after_cancel", pos sellerAfter ice),
            ("buyer_position_after_cancel", pos buyerAfter ice),
            ("seller_cash_before_cancel", cash sellerBefore),
            ("seller_cash_after_cancel", cash sellerAfter),
            ("iceberg_removed", boolean (not (Option.isSome (OrderBook.findOrder currentBook 42)))),
            ("sibling_preserved", boolean (Option.isSome (OrderBook.findOrder otherBook 42))),
            ("trade_count", integer (ExchangeSim.totalTrades cancelled)),
            ("volume", number (ExchangeSim.totalVolume cancelled)),
            ("journal_after_cancel", integer (EventJournal.size (ExchangeSim.getJournal cancelled))),
            ("trades", array (List.map tradeJSON trades)),
            ("events", array (List.map eventJSON (EventJournal.replayEvents (ExchangeSim.getJournal cancelled))))
          ])
        ]
      end

  fun run () = print (render () ^ "\n")
end
