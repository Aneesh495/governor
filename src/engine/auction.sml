(* auction.sml
 * Implementation of Call Auction clearing and batch uncrossing.
 *)

structure Auction :> AUCTION =
struct
  type uncross_result = {
    clearing_price : Types.price option,
    cleared_volume : Types.qty,
    imbalance : Types.qty,
    trades : Trade.trade list,
    book : OrderBook.book
  }

  fun calculateIndicativePrice (b : OrderBook.book) (refP : Types.price)
      : (Types.price * Types.qty * Types.qty) option =
      let
        val bids = OrderBook.topBids b (OrderBook.bidDepth b)
        val asks = List.rev (OrderBook.topAsks b (OrderBook.askDepth b))
        val supply = List.foldl (fn ((_, q, _), total) => total + q) 0 asks

        (* Both lists descend by price. At a candidate level, demand includes
         * bids at and above it; supply still includes asks at and below it.
         * Fully tied candidates retain the previous priority: ask-only levels
         * first, then higher price within the same group. *)
        fun consider (p, demand, remaining, askOnly, best) =
            let
              val volume = LargeInt.min (demand, remaining)
              val imbalance = LargeInt.abs (demand - remaining)
              val distance = LargeInt.abs (p - refP)
              val candidate = (p, volume, imbalance, distance, askOnly)
              fun better (bp, bv, bi, bd, ba) =
                  volume > bv orelse
                  (volume = bv andalso
                   (imbalance < bi orelse
                    (imbalance = bi andalso
                     (distance < bd orelse
                      (distance = bd andalso
                       ((askOnly andalso not ba) orelse
                        (askOnly = ba andalso p > bp)))))))
            in
              if volume <= 0 then best
              else case best of
                       NONE => SOME candidate
                     | SOME current => if better current then SOME candidate else best
            end

        fun scan ([], [], _, _, best) = best
          | scan ((p, q, _) :: bs, [], demand, remaining, best) =
              scan (bs, [], demand + q, remaining,
                    consider (p, demand + q, remaining, false, best))
          | scan ([], (p, q, _) :: rest, demand, remaining, best) =
              scan ([], rest, demand, remaining - q,
                    consider (p, demand, remaining, true, best))
          | scan (bids as (bp, bq, _) :: bs, asks as (ap, aq, _) :: rest,
                  demand, remaining, best) =
              if bp > ap then
                scan (bs, asks, demand + bq, remaining,
                      consider (bp, demand + bq, remaining, false, best))
              else if ap > bp then
                scan (bids, rest, demand, remaining - aq,
                      consider (ap, demand, remaining, true, best))
              else
                scan (bs, rest, demand + bq, remaining - aq,
                      consider (bp, demand + bq, remaining, false, best))
      in
        case scan (bids, asks, 0, supply, NONE) of
            NONE => NONE
          | SOME (p, volume, imbalance, _, _) => SOME (p, volume, imbalance)
      end

  fun uncross { book, reference_price, nextMatchId, timestamp } : uncross_result =
      case calculateIndicativePrice book reference_price of
          NONE =>
            {
              clearing_price = NONE,
              cleared_volume = 0,
              imbalance = 0,
              trades = [],
              book = book
            }
        | SOME (clearP, totalVol, imb) =>
            let
              (* Collect all crossing bids and asks *)
              fun collectCrossingBids (b : OrderBook.book, acc) =
                  case OrderBook.getBestBidLevel b of
                      NONE => (b, List.concat (List.rev acc))
                    | SOME lvl =>
                        if #price lvl >= clearP then
                          let
                            val orders = PriceLevel.getOrders lvl
                            val b' = OrderBook.removeBidLevel b (#price lvl)
                          in
                            collectCrossingBids (b', orders :: acc)
                          end
                        else
                          (b, List.concat (List.rev acc))

              fun collectCrossingAsks (b : OrderBook.book, acc) =
                  case OrderBook.getBestAskLevel b of
                      NONE => (b, List.concat (List.rev acc))
                    | SOME lvl =>
                        if #price lvl <= clearP then
                          let
                            val orders = PriceLevel.getOrders lvl
                            val b' = OrderBook.removeAskLevel b (#price lvl)
                          in
                            collectCrossingAsks (b', orders :: acc)
                          end
                        else
                          (b, List.concat (List.rev acc))

              val (bWithoutBids, crossingBids) = collectCrossingBids (book, [])
              val (bEmptyCrossing, crossingAsks) = collectCrossingAsks (bWithoutBids, [])

              (* Match crossing orders against each other at clearing price clearP *)
              (* The indicative curve contains displayed quantities only.
               * Exhausted displayed iceberg slices are held outside this batch,
               * then replenished at the tail of their original price level. *)
              fun matchCross ([], asks, b, trades, replenished, _) = (b, trades, [], asks, replenished)
                | matchCross (bids, [], b, trades, replenished, _) = (b, trades, bids, [], replenished)
                | matchCross (bids, asks, b, trades, replenished, volLeft) =
                    if volLeft <= 0 then (b, trades, bids, asks, replenished)
                    else
                      let
                        val bOrd = hd bids
                        val aOrd = hd asks
                        val fillQty =
                            let
                              val bAvail = #leaves_qty bOrd
                              val aAvail = #leaves_qty aOrd
                              val minAvail = if bAvail < aAvail then bAvail else aAvail
                            in
                              if minAvail < volLeft then minAvail else volLeft
                            end

                        val matchId = nextMatchId ()
                        val trade = Trade.create {
                          match_id = matchId,
                          symbol = #symbol bOrd,
                          price = clearP,
                          qty = fillQty,
                          maker_order_id = #id aOrd,
                          taker_order_id = #id bOrd,
                          maker_client_id = #client_id aOrd,
                          taker_client_id = #client_id bOrd,
                          aggressor_side = Types.Buy,
                          timestamp = timestamp
                        }

                        val updatedBOrd = Order.executeFill bOrd fillQty timestamp
                        val updatedAOrd = Order.executeFill aOrd fillQty timestamp

                        val nextBids =
                            if #leaves_qty updatedBOrd > 0 then updatedBOrd :: tl bids
                            else tl bids
                        val nextAsks =
                            if #leaves_qty updatedAOrd > 0 then updatedAOrd :: tl asks
                            else tl asks

                        fun queueReplenishment (ord : Order.order, pending) =
                            if #leaves_qty ord = 0 andalso #hidden_qty ord > 0 then
                              Order.replenishIceberg ord timestamp :: pending
                            else pending
                        val pending = queueReplenishment (updatedAOrd,
                                        queueReplenishment (updatedBOrd, replenished))
                        val updatedB = OrderBook.recordTrade b clearP fillQty timestamp
                      in
                        matchCross (nextBids, nextAsks, updatedB, trade :: trades, pending,
                                    volLeft - fillQty)
                      end

              val (bWithTrades, generatedTrades, unfulfilledBids, unfulfilledAsks, replenished) =
                  matchCross (crossingBids, crossingAsks, bEmptyCrossing, [], [], totalVol)

              (* Re-insert any residual unfilled portions back into the book *)
              val finalBook = List.foldl (fn (ord, curB) => OrderBook.insertOrder curB ord) bWithTrades unfulfilledBids
              val finalBook = List.foldl (fn (ord, curB) => OrderBook.insertOrder curB ord) finalBook unfulfilledAsks
              val finalBook = List.foldl (fn (ord, curB) => OrderBook.insertOrder curB ord)
                                          finalBook (List.rev replenished)
            in
              {
                clearing_price = SOME clearP,
                cleared_volume = totalVol,
                imbalance = imb,
                trades = List.rev generatedTrades,
                book = finalBook
              }
            end
end
