# Pre-trade admission in the synthetic exchange

The native SML risk engine is an admission filter for the offline simulation,
not a production broker risk or regulatory compliance system. It takes an
immutable trader snapshot, rejects a candidate without mutating that snapshot,
or returns an updated snapshot.

## Quantity and exact notional

For an active order let V be visible remaining units and H hidden remaining
units. Its commitment is Q = V + H. The display peak is not a risk boundary.
A candidate with no positive visible amount, negative hidden amount, or
inactive status is rejected. Priced candidates require a positive price.

Prices are integers in units of 10^-8 currency units, with scale S = 10^8.
Quantities and limit amounts are integer units. The order notional constraint
is checked by comparing P * Q <= Nmax * S, without intermediate truncation or
floating point. Equality is allowed; a single scaled tick above the
boundary is rejected. LargeInt arithmetic
avoids fixed-width product overflow. Computing floor(P * Q / S) before
comparison would incorrectly admit an amount just over the limit.

Current settled symbol position is s. Let B and S be the summed remaining
buy and sell units for the same client and symbol, including the candidate.
Every possible subset of outstanding fills keeps the settled position in
[s - S, s + B], because each sell is nonpositive and each buy nonnegative.
Check both endpoints independently against the configured asymmetric limits.
Opposite-side commitments cannot cancel one another before settlement.

Each open order is keyed by (symbol, order ID), recording client, side,
original submitted price and full remaining units. An active duplicate
identity is rejected. The per-client aggregate priced commitment is the
exact sum of P * Q across all symbols and both sides, compared in scaled
units with max_gross_exposure * Types.priceScale. This is an open-order
cap, not marked gross portfolio exposure. A zero-priced market candidate
retains the simulator's existing unpriced representation; its quantity
counts toward position bounds, but no actual price bound is inferred.

## Other checks and scope

The order-quantity, exact order-notional, message-rate and single-candidate
position checks run before the self-match evaluator. The rate counter uses a
fixed one-second timestamp window. CancelNewest rejects the incoming order;
other self-match actions are not coordinated by this admission function.

Admission creates a new immutable reservation map. Trade execution reduces
both matched reservations by the exact filled quantity at their original
limit prices; cash and settled position use the actual execution. After
matching, the simulator reconciles terminal incoming orders against the
resulting book; a nonresting residual is released. The displayed legacy
integer open exposure is now floor(sum(P * Q) / Types.priceScale), so
fractional components are accumulated before rounding. Admission itself
compares the exact unrounded amount. The map is persistent; this implementation
scans the reservations to derive sums and does not claim constant-time risk
lookup or production throughput.

The simulator supports owner-checked cancellation of a resting order. Before
publishing a cancellation event, the removed book record must agree with its
reservation by client, side, original price and full visible plus hidden
remaining quantity. Settlement is not reversed; other symbols and orders are
untouched. Invalid or repeated cancellations do not append journal entries.

Each accepted synthetic execution has a global match ID and an immutable
full record. Exact replay returns the previous risk snapshot even after both
reservations are exhausted; conflicting reuse is rejected before checking
current orders. New executions must match both reservations, their owners,
directions, remaining quantity and submitted price bounds (except the
existing zero-priced market representation). The simulator checks the entire
batch against provisional risk snapshots before committing its match-ID
cursor, counters, event journal, book and L1 update. The persistent execution
index grows with accepted synthetic matches; it is not a durable external
replay service, and the simulator's journal and counters remain shared mutable
objects rather than immutable historical snapshots.

This does not implement a general external cancel/replace reconciliation
protocol, durable exactly-once external execution replay, reference marks for
settled positions, cash sufficiency or price collars. A real gross
portfolio measure needs reference prices; an unpriced market order has
no guaranteed execution notional. Circuit breaker code is separate.
The simulated matcher is not a production broker or compliance system.

## Verification

The standard native test harness in test/run_tests.sml loads
test/test_risk.sml. The Full Commitment Admission suite checks hidden quantity
against quantity/notional and both signed position bounds, exact equality,
one-tick excess, inactive and invalid candidates, the existing market
representation, and immutable input state. The Outstanding Commitment Limits suite tests both directional endpoints,
client/symbol isolation, duplicate identities, and fractional aggregate
caps. Simulation Commitment Lifecycle exercises original-price partial-fill
release and terminal IOC/FOK/post-only/market outcomes through ExchangeSim.
The bounded fill-subset oracle independently enumerates every subset of
accepted orders for 1,296 four-order sequences, checks each subsequent
admission including rejected prefixes, and compares 5,184 decisions.
Synthetic Execution Identity exercises replay and conflicting IDs, invalid
owners, sides, quantity and price bounds, distinct and terminal matches.
Synthetic Iceberg Cancellation traverses the actual matcher, replenishes the
maker, cancels five remaining units, preserves another symbol with the same
order ID, and checks journal and feed state. Run make test for the full suite.


## Installed deterministic receipt

After `make all`, run:

```sh
./bin/governor --risk-receipt
python3 tools/verify_risk_cli.py bin/governor
```

The command emits one versioned JSON object from the **native** synthetic
risk and exchange implementations. The fixture uses fixed invented symbols,
order identities and timestamps. Its admission section probes aggregate
position capacity (6 plus 5 rejected, 6 plus 4 accepted). A separately
admitted instance verifies a match ID's exact replay and conflicting reuse.
The lifecycle section executes a ten-unit iceberg with a three-unit visible
peak, consumes five units in two fills, checks the exact five-unit residual
and cancels it. A same-ID sibling in another symbol remains intact.
The receipt records the native settled positions, original-price open
commitments, journal events, and rejection controls. It does not model
market demand, estimate execution performance or execute real orders.

The independent installed verifier computes expected values from quantity,
price and timeline arithmetic, compares every receipt field and verifies
byte-identical repeated subprocess output and rejection of trailing or
leading arguments. CI repeats this verifier on a detached source kit.
