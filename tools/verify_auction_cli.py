#!/usr/bin/env python3
"""Check the installed Governor auction receipt against a literal finite reference."""
import itertools
import pathlib
import subprocess
import sys
import tempfile

binary = pathlib.Path(sys.argv[1]).resolve()

def invoke(path, ref, orders, *, ok=True):
    text = f"reference,{ref}\n" + "".join(
        f"order,{ident},{side},{price},{qty},{peak}\n"
        for ident, side, price, qty, peak in orders
    )
    return run_text(path, text, ok=ok)

def run_text(path, text, *, ok):
    path.write_text(text, encoding="ascii")
    result = subprocess.run([str(binary), "--auction", str(path)], input="", text=True,
                            capture_output=True, timeout=5, check=False)
    if not ok:
        assert result.returncode != 0 and not result.stdout and result.stderr, result
        return None
    assert result.returncode == 0, result.stderr
    return result.stdout

def literal(ref, orders):
    bids = {price for _, side, price, _, _ in orders if side == "B"}
    asks = {price for _, side, price, _, _ in orders if side == "S"}
    state = {ident: [side, price, min(qty, peak) if peak else qty,
                     max(qty-peak, 0) if peak else 0, 0, peak]
             for ident, side, price, qty, peak in orders}
    candidates = []
    for p in bids | asks:
        demand = sum(v[2] for v in state.values() if v[0] == "B" and v[1] >= p)
        supply = sum(v[2] for v in state.values() if v[0] == "S" and v[1] <= p)
        vol, imbalance = min(demand, supply), abs(demand-supply)
        if vol:
            candidates.append((-vol, imbalance, abs(p-ref), 0 if p in asks-bids else 1, -p))
    lines = []
    if not candidates:
        lines.append("AUCTION,NONE,0,0")
        volume = 0
    else:
        negvol, imb, _, _, negp = min(candidates)
        p, volume = -negp, -negvol
        lines.append(f"AUCTION,{p},{volume},{imb}")
        left = volume
        buyer = sorted((i for i in state if state[i][0] == "B" and state[i][1] >= p),
                       key=lambda i: (-state[i][1], list(state).index(i)))
        seller = sorted((i for i in state if state[i][0] == "S" and state[i][1] <= p),
                        key=lambda i: (state[i][1], list(state).index(i)))
        b = a = 0
        match = 1
        while left:
            bid, ask = buyer[b], seller[a]
            amount = min(left, state[bid][2], state[ask][2])
            assert amount > 0
            lines.append(f"TRADE,{match},{ask},{bid},{p},{amount}")
            match += 1
            for ident in (bid, ask):
                state[ident][2] -= amount
                state[ident][4] += amount
            left -= amount
            b += state[bid][2] == 0
            a += state[ask][2] == 0
        for v in state.values():
            if v[2] == 0 and v[3]:
                peak = min(v[3], v[5])
                v[2], v[3] = peak, v[3]-peak
    remaining = 0
    for ident, (side, price, visible, hidden, cum, _) in state.items():
        if visible:
            remaining += 1
            lines.append(f"REST,{ident},{side},{price},{visible},{hidden},{cum}")
    lines.append(f"BOOK,{remaining},{volume}")
    return "\n".join(lines) + "\n"

with tempfile.TemporaryDirectory() as folder:
    path = pathlib.Path(folder) / "auction.csv"
    specs = [(1,"B",120), (2,"B",110), (3,"S",100), (4,"S",110)]
    cases = 0
    for qtys in itertools.product(range(3), repeat=4):
        orders = [(*spec, q, 0) for spec, q in zip(specs, qtys) if q]
        for ref in (100,110,120):
            actual = invoke(path,ref,orders)
            assert actual == literal(ref,orders), (ref,orders,actual,literal(ref,orders))
            cases += 1
    for side in ("B","S"):
        opposite = "S" if side == "B" else "B"
        orders = [(1,side,100,10,3),(2,side,100,2,0),(3,opposite,100,4,0)]
        actual = invoke(path,100,orders)
        assert actual == literal(100,orders)
        assert actual == invoke(path,100,orders), "nonrepeatable receipt"
        cases += 1
    # Input order, not numeric ID, determines priority at a shared price.
    fifo_cases = (
        [(91,"B",100,5,2),(17,"B",100,3,0),(63,"S",100,2,0),(4,"S",100,2,0)],
        [(91,"S",100,5,2),(17,"S",100,3,0),(63,"B",100,2,0),(4,"B",100,2,0)],
    )
    fifo_count = 0
    for fixture in fifo_cases:
        trade_sequences = set()
        for permutation in itertools.permutations(fixture):
            actual = invoke(path, 100, permutation)
            assert actual == literal(100, permutation), (permutation, actual)
            trade_sequences.add(tuple(row for row in actual.splitlines()
                                      if row.startswith("TRADE,")))
            fifo_count += 1
        assert len(trade_sequences) > 1, "permutations must exercise distinct allocations"
    assert fifo_count == 48
    full = [(10_000_000_000 + i, "B", 100, 1, 0) for i in range(4096)]
    assert invoke(path, 100, full) == literal(100, full)
    invoke(path, 100, full + [(99, "S", 100, 1, 0)], ok=False)
    for text in (
        "reference,100\norder,1,B,10,2,0\norder,1,S,10,1,0\n",
        "reference,100\norder,1,X,10,2,0\n",
        "reference,100\norder,1,B,10x,2,0\n",
        "reference,100\norder,1,B,10,0,0\n",
        "reference,100\norder,1,B,10,2,3\n",
        "reference,100\norder,1,B,10,2\n",
        "reference,0\n",
        "reference,100\n" + "x" * 1048576,
    ):
        run_text(path,text,ok=False)
    assert cases == 245
    print(f"Verified {cases + fifo_count + 1} independent native auction receipts (including {fifo_count} FIFO permutations and 4096 orders) and nine rejected inputs.")
