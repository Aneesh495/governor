(* risk_engine.sml
 * Immutable pre-trade commitments for the offline synthetic exchange.
 *)

structure RiskEngine :> RISK_ENGINE =
struct
  structure ClientKey = struct
    type ord_key = Types.client_id
    val compare = String.compare
  end
  structure ClientMap = RedBlackMapFn (ClientKey)

  structure OrderKey = struct
    type ord_key = Types.symbol_id * Types.order_id
    fun compare ((sym1, id1), (sym2, id2)) =
        case String.compare (sym1, sym2) of
            EQUAL => LargeInt.compare (id1, id2)
          | order => order
  end
  structure OrderMap = RedBlackMapFn (OrderKey)

  type reservation = {
    client : Types.client_id,
    side : Types.side,
    price : Types.price,
    remaining : Types.qty
  }

  type engine = {
    limits_map : RiskLimits.limits ClientMap.map,
    state_map : TraderState.state ClientMap.map,
    reservations : reservation OrderMap.map
  }

  fun create () : engine = {
      limits_map = ClientMap.empty,
      state_map = ClientMap.empty,
      reservations = OrderMap.empty
    }

  fun registerClient (eng : engine) (clientId : Types.client_id)
      (lim : RiskLimits.limits) (initialCash : LargeInt.int) : engine =
      let
        val state = case ClientMap.find (#state_map eng, clientId) of
                        SOME existing => existing
                      | NONE => TraderState.create clientId initialCash
      in
        {
          limits_map = ClientMap.insert (#limits_map eng, clientId, lim),
          state_map = ClientMap.insert (#state_map eng, clientId, state),
          reservations = #reservations eng
        }
      end

  fun getLimits (eng : engine) (clientId : Types.client_id) =
      ClientMap.find (#limits_map eng, clientId)

  fun getTraderState (eng : engine) (clientId : Types.client_id) =
      ClientMap.find (#state_map eng, clientId)

  (* Exact scaled amount includes every priced reservation for the client;
   * directional quantities include only the selected symbol. *)
  fun commitments reservations client sym =
      OrderMap.foldli
        (fn ((orderSym, _), r : reservation, (buys, sells, scaled)) =>
          if #client r <> client then (buys, sells, scaled)
          else
            let
              val amount = scaled + #price r * #remaining r
            in
              if orderSym <> sym then (buys, sells, amount)
              else case #side r of
                       Types.Buy => (buys + #remaining r, sells, amount)
                     | Types.Sell => (buys, sells + #remaining r, amount)
            end)
        (0, 0, 0) reservations

  fun applyExposure state reservations client =
      let
        val (_, _, scaled) = commitments reservations client ""
        val old = TraderState.openExposure state
        val cleared = TraderState.removeOpenExposure state old
      in
        TraderState.addOpenExposure cleared (scaled div Types.priceScale)
      end

  fun withState (eng : engine) client state reservations : engine =
      {
        limits_map = #limits_map eng,
        state_map = ClientMap.insert (#state_map eng, client,
          applyExposure state reservations client),
        reservations = reservations
      }

  fun validateOrder { engine = eng, book, order = ord, timestamp } : (engine, string) Result.result =
      let
        val client = #client_id ord
        val sym = #symbol ord
        val key = (sym, #id ord)
        val lim = case getLimits eng client of
                      SOME l => l
                    | NONE => RiskLimits.defaultLimits client
        val state = case getTraderState eng client of
                        SOME s => s
                      | NONE => TraderState.create client 1000000000
        val qty = #leaves_qty ord + #hidden_qty ord
        val p = #price ord
        val amount = p * qty
        val unpricedMarket = case #order_type ord of Types.Market => p = 0 | _ => false
      in
        if OrderBook.symbol book <> sym then
          Result.err "Order symbol does not match the book"
        else if OrderMap.inDomain (#reservations eng, key) orelse
                Option.isSome (OrderBook.findOrder book (#id ord)) then
          Result.err "Active order identity already exists"
        else if not (Order.isActive ord) orelse #leaves_qty ord <= 0 orelse
                #hidden_qty ord < 0 orelse qty <= 0 then
          Result.err "Order must be active with positive remaining quantity"
        else if p <= 0 andalso not unpricedMarket then
          Result.err "Priced order must have a positive price"
        else if qty > #max_order_qty lim then
          Result.err "Order quantity exceeds max limit"
        else if amount > #max_order_notional lim * Types.priceScale then
          Result.err "Exact order notional exceeds max limit"
        else if TraderState.messageRateInLastSecond state timestamp >= #max_orders_per_second lim then
          Result.err "Message rate exceeded"
        else
          let
            val (buys, sells, openAmount) = commitments (#reservations eng) client sym
            val pos = TraderState.getPosition state sym
            val longEnd = pos + buys + (case #side ord of Types.Buy => qty | Types.Sell => 0)
            val shortEnd = pos - sells - (case #side ord of Types.Buy => 0 | Types.Sell => qty)
          in
            if longEnd > #max_long_position lim then
              Result.err "Worst-case long position exceeds limit"
            else if shortEnd < ~ (#max_short_position lim) then
              Result.err "Worst-case short position exceeds limit"
            else if openAmount + amount > #max_gross_exposure lim * Types.priceScale then
              Result.err "Priced open-order commitments exceed limit"
            else
              case SelfMatch.evaluateSMP { book = book, order = ord, mode = #smp_mode lim } of
                  SelfMatch.CancelIncoming reason => Result.err ("Self-Match Prevention triggered: " ^ reason)
                | _ =>
                    let
                      val reservation : reservation = {
                        client = client, side = #side ord, price = p, remaining = qty
                      }
                      val reservations = OrderMap.insert (#reservations eng, key, reservation)
                    in
                      Result.ok (withState eng client
                        (TraderState.recordMessage state timestamp) reservations)
                    end
          end
      end

  fun deduct reservations key (r : reservation) qty =
      if #remaining r = qty then OrderMap.delete (reservations, key)
      else OrderMap.insert (reservations, key, {
        client = #client r, side = #side r, price = #price r,
        remaining = #remaining r - qty
      })

  (* A trade reduces both exact reservations at their original submitted
   * limit prices. Settlement cash uses the actual execution price. *)
  fun recordTradeExecution (eng : engine) (t : Trade.trade) : engine =
      let
        val sym = #symbol t
        val makerKey = (sym, #maker_order_id t)
        val takerKey = (sym, #taker_order_id t)
        val makerSide = Types.oppositeSide (#aggressor_side t)
        val takerSide = #aggressor_side t
        val qty = #qty t
        val price = #price t
        fun valid (r : reservation) client side =
            #client r = client andalso #side r = side andalso
            qty > 0 andalso qty <= #remaining r andalso price > 0
        fun apply eng client side reservations =
            case getTraderState eng client of
                NONE => eng
              | SOME state =>
                  withState eng client
                    (TraderState.updatePositionOnTrade state sym side qty price) reservations
      in
        if makerKey = takerKey then eng
        else case (OrderMap.find (#reservations eng, makerKey),
                   OrderMap.find (#reservations eng, takerKey)) of
            (SOME maker, SOME taker) =>
              if valid maker (#maker_client_id t) makerSide andalso
                 valid taker (#taker_client_id t) takerSide then
                let
                  val remaining = deduct (deduct (#reservations eng) makerKey maker qty)
                    takerKey taker qty
                  val afterMaker = apply eng (#maker_client_id t) makerSide remaining
                in
                  apply afterMaker (#taker_client_id t) takerSide remaining
                end
              else eng
          | _ => eng
      end

  (* The matcher may terminate an incoming order with an unfilled residual.
   * Reconcile against the actual resulting book rather than status alone. *)
  fun finishOrder (eng : engine) (book : OrderBook.book) (ord : Order.order) : engine =
      let
        val client = #client_id ord
        val key = (#symbol ord, #id ord)
      in
        if OrderBook.symbol book <> #symbol ord orelse
           Option.isSome (OrderBook.findOrder book (#id ord)) then eng
        else case (OrderMap.find (#reservations eng, key), getTraderState eng client) of
            (SOME r, SOME state) =>
              if #client r = client then
                withState eng client state (OrderMap.delete (#reservations eng, key))
              else eng
          | _ => eng
      end
end
