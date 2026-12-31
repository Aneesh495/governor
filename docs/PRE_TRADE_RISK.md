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

Current settled symbol position is s. Admission checks s + Q for a buy or
s - Q for a sell against the configured asymmetric bounds. It does not yet
include other outstanding same-side orders. A zero-priced market candidate
retains the simulator's existing unpriced representation; no actual execution
price or notional bound is inferred from zero.

## Other checks and scope

The order-quantity, exact order-notional, message-rate and single-candidate
position checks run before the self-match evaluator. The rate counter uses a
fixed one-second timestamp window. CancelNewest rejects the incoming order;
other self-match actions are not coordinated by this admission function.

The existing scalar open-exposure statistic records floor(P * Q / S) and
reduces it using executed trade notional. It is not a per-order reservation
ledger; it cannot accurately account for price improvement, cancellation, or
unpriced execution, and the configured max_gross_exposure is not yet enforced.
A true gross position measure also needs reference marks. Cash sufficiency,
price collars, cumulative outstanding-order position bounds, and compliance
guarantees are outside this implementation's admission contract. Circuit
breaker code is separate from this filter.

## Verification

The standard native test harness in test/run_tests.sml loads
test/test_risk.sml. The Full Commitment Admission suite checks hidden quantity
against quantity/notional and both signed position bounds, exact equality,
one-tick excess, inactive and invalid candidates, the existing market
representation, and immutable input state. Run make test for the full suite.
