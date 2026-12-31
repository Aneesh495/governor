#!/usr/bin/env python3
"""Independent installed-process checks for Governor's fixed offline receipt."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile


def main():
    binary = Path(sys.argv[1]).resolve()
    scale = 100_000_000
    initial_cash = 1_000_000_000
    maker_qty, peak, taker_qty = 10, 3, 5
    maker_price, taker_price = 2, 3
    other_qty, other_price = 4, 1
    fills = [min(peak, taker_qty), taker_qty - min(peak, taker_qty)]
    leftover = maker_qty - sum(fills)
    replenished = min(peak, maker_qty - fills[0])
    visible = replenished - fills[1]
    hidden = leftover - visible
    trade_rows = [
        {"match_id": i + 1, "symbol": "FIXTURE-A",
         "maker_order_id": 42, "taker_order_id": 43, "qty": qty,
         "price_scaled": maker_price * scale, "timestamp_ns": 100}
        for i, qty in enumerate(fills)
    ]
    events = [
        {"sequence": 1, "symbol": "FIXTURE-A", "timestamp_ns": 100,
         "kind": "added", "order_id": 42, "qty": maker_qty},
        {"sequence": 2, "symbol": "FIXTURE-B", "timestamp_ns": 100,
         "kind": "added", "order_id": 42, "qty": other_qty},
        {"sequence": 3, "symbol": "FIXTURE-A", "timestamp_ns": 100,
         "kind": "added", "order_id": 43, "qty": taker_qty},
    ] + [
        {"sequence": i + 4, "symbol": "FIXTURE-A", "timestamp_ns": 100,
         "kind": "executed", "match_id": i + 1, "maker_order_id": 42,
         "taker_order_id": 43, "qty": qty}
        for i, qty in enumerate(fills)
    ] + [
        {"sequence": 6, "symbol": "FIXTURE-A", "timestamp_ns": 200,
         "kind": "cancelled", "order_id": 42},
    ]
    expected = {
        "schema": 1,
        "scope": "offline_synthetic_only",
        "price_scale": scale,
        "admission": {
            "first_open": 6, "aggregate_rejected": 6 + 5 > 10,
            "earlier_snapshot_open": 6, "boundary_open": 6 + 4,
        },
        "execution_identity": {
            "first_match_id": 1, "initial_position": 0,
            "settled_position": fills[0], "replay_position": fills[0],
            "conflicting_identity_rejected": True,
            "settled_open": (taker_qty - fills[0]) * taker_price,
        },
        "lifecycle": {
            "initial_open": maker_qty * maker_price,
            "two_symbol_open": maker_qty * maker_price + other_qty * other_price,
            "remaining_open_before_cancel": leftover * maker_price + other_qty * other_price,
            "remaining_visible": visible, "remaining_hidden": hidden,
            "wrong_owner_rejected": True, "repeated_cancel_rejected": True,
            "journal_before_cancel": len(events) - 1,
            "journal_after_wrong_owner": len(events) - 1,
            "remaining_open_after_cancel": other_qty * other_price,
            "seller_position_before_cancel": -sum(fills),
            "seller_position_after_cancel": -sum(fills),
            "buyer_position_after_cancel": sum(fills),
            "seller_cash_before_cancel": initial_cash + sum(fills) * maker_price,
            "seller_cash_after_cancel": initial_cash + sum(fills) * maker_price,
            "iceberg_removed": True, "sibling_preserved": True,
            "trade_count": len(fills), "volume": sum(fills),
            "journal_after_cancel": len(events), "trades": trade_rows,
            "events": events,
        },
    }
    with tempfile.TemporaryDirectory(prefix="governor-risk-receipt-") as directory:
        def run(*args):
            return subprocess.run([str(binary), *args], cwd=directory,
                                  stdin=subprocess.DEVNULL, capture_output=True, timeout=10,
                                  check=False)
        first = run("--risk-receipt")
        second = run("--risk-receipt")
        assert first.returncode == second.returncode == 0, (first.stderr, second.stderr)
        assert first.stderr == second.stderr == b"", (first.stderr, second.stderr)
        actual = json.loads(first.stdout)
        assert actual == expected, (actual, expected)
        assert first.stdout == second.stdout, "receipt bytes changed across independent processes"
        for args in (
            ("--risk-receipt", "--sim", "1"),
            ("--symbol", "FIXTURE", "--risk-receipt"),
            ("--risk-receipt", "--risk-receipt"),
        ):
            invalid = run(*args)
            assert invalid.returncode != 0 and not invalid.stdout, invalid
            assert b"must be used alone" in invalid.stderr, invalid.stderr
        assert b"--risk-receipt" in run("--help").stdout
    print("Verified native offline risk receipt: aggregate admission, replay conflict, two iceberg fills, exact cancellation, six ordered events, byte-identical repeat and three rejected invocations.")


if __name__ == "__main__":
    main()
