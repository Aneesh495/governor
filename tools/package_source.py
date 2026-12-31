#!/usr/bin/env python3
"""Build a deterministic Governor source archive from explicit tracked paths."""
import hashlib
import io
import stat
import subprocess
import sys
import tarfile
from pathlib import Path, PurePosixPath

ROOT = Path(__file__).resolve().parents[1]
FILES = [
    (".editorconfig", 0o644),
    (".gitattributes", 0o644),
    (".gitignore", 0o644),
    ("Makefile", 0o644),
    ("README.md", 0o644),
    ("SECURITY.md", 0o644),
    ("data/synthetic_orders.csv", 0o644),
    ("docs/ARCHITECTURE.md", 0o644),
    ("docs/AUCTION_INVARIANTS.md", 0o644),
    ("docs/BENCHMARKS.md", 0o644),
    ("docs/DEVELOPER_GUIDE.md", 0o644),
    ("docs/MARKET_DATA_SPEC.md", 0o644),
    ("docs/MATCHING_ALGORITHMS.md", 0o644),
    ("docs/PRE_TRADE_RISK.md", 0o644),
    ("docs/PROTOCOL_SPEC.md", 0o644),
    ("docs/SOURCE_KIT.md", 0o644),
    ("examples/auction_batch.csv", 0o644),
    ("governor.mlb", 0o644),
    ("src/book/book_manager.sig", 0o644),
    ("src/book/book_manager.sml", 0o644),
    ("src/book/order.sig", 0o644),
    ("src/book/order.sml", 0o644),
    ("src/book/order_book.sig", 0o644),
    ("src/book/order_book.sml", 0o644),
    ("src/book/order_modify.sig", 0o644),
    ("src/book/order_modify.sml", 0o644),
    ("src/book/price_level.sig", 0o644),
    ("src/book/price_level.sml", 0o644),
    ("src/cli/ansi.sig", 0o644),
    ("src/cli/ansi.sml", 0o644),
    ("src/cli/auction_replay.sml", 0o644),
    ("src/cli/cli_args.sig", 0o644),
    ("src/cli/cli_args.sml", 0o644),
    ("src/cli/depth_ladder.sig", 0o644),
    ("src/cli/depth_ladder.sml", 0o644),
    ("src/cli/operator_console.sig", 0o644),
    ("src/cli/operator_console.sml", 0o644),
    ("src/cli/risk_receipt.sml", 0o644),
    ("src/cli/trade_blotter.sig", 0o644),
    ("src/cli/trade_blotter.sml", 0o644),
    ("src/core/byte_buffer.sig", 0o644),
    ("src/core/byte_buffer.sml", 0o644),
    ("src/core/fifo_queue.sig", 0o644),
    ("src/core/fifo_queue.sml", 0o644),
    ("src/core/latency_histogram.sig", 0o644),
    ("src/core/latency_histogram.sml", 0o644),
    ("src/core/red_black_map.sig", 0o644),
    ("src/core/red_black_map.sml", 0o644),
    ("src/core/result.sig", 0o644),
    ("src/core/result.sml", 0o644),
    ("src/core/ring_buffer.sig", 0o644),
    ("src/core/ring_buffer.sml", 0o644),
    ("src/core/time_util.sig", 0o644),
    ("src/core/time_util.sml", 0o644),
    ("src/core/types.sig", 0o644),
    ("src/core/types.sml", 0o644),
    ("src/core/word_util.sig", 0o644),
    ("src/core/word_util.sml", 0o644),
    ("src/engine/auction.sig", 0o644),
    ("src/engine/auction.sml", 0o644),
    ("src/engine/bracket_order.sig", 0o644),
    ("src/engine/bracket_order.sml", 0o644),
    ("src/engine/circuit_breaker.sig", 0o644),
    ("src/engine/circuit_breaker.sml", 0o644),
    ("src/engine/matcher.sig", 0o644),
    ("src/engine/matcher.sml", 0o644),
    ("src/engine/matching_policy.sig", 0o644),
    ("src/engine/matching_policy.sml", 0o644),
    ("src/engine/microprice.sig", 0o644),
    ("src/engine/microprice.sml", 0o644),
    ("src/engine/oco_manager.sig", 0o644),
    ("src/engine/oco_manager.sml", 0o644),
    ("src/engine/stop_order_manager.sig", 0o644),
    ("src/engine/stop_order_manager.sml", 0o644),
    ("src/engine/trade.sig", 0o644),
    ("src/engine/trade.sml", 0o644),
    ("src/engine/trailing_stop.sig", 0o644),
    ("src/engine/trailing_stop.sml", 0o644),
    ("src/engine/vwap_calculator.sig", 0o644),
    ("src/engine/vwap_calculator.sml", 0o644),
    ("src/main.sml", 0o644),
    ("src/marketdata/audit_trail.sig", 0o644),
    ("src/marketdata/audit_trail.sml", 0o644),
    ("src/marketdata/event_journal.sig", 0o644),
    ("src/marketdata/event_journal.sml", 0o644),
    ("src/marketdata/level1_feed.sig", 0o644),
    ("src/marketdata/level1_feed.sml", 0o644),
    ("src/marketdata/level2_feed.sig", 0o644),
    ("src/marketdata/level2_feed.sml", 0o644),
    ("src/marketdata/market_data_event.sig", 0o644),
    ("src/marketdata/market_data_event.sml", 0o644),
    ("src/net/gateway_session.sig", 0o644),
    ("src/net/gateway_session.sml", 0o644),
    ("src/net/order_gateway.sig", 0o644),
    ("src/net/order_gateway.sml", 0o644),
    ("src/protocol/binary_codec.sig", 0o644),
    ("src/protocol/binary_codec.sml", 0o644),
    ("src/protocol/fix_message.sig", 0o644),
    ("src/protocol/fix_message.sml", 0o644),
    ("src/protocol/json_codec.sig", 0o644),
    ("src/protocol/json_codec.sml", 0o644),
    ("src/protocol/sbe_codec.sig", 0o644),
    ("src/protocol/sbe_codec.sml", 0o644),
    ("src/risk/fee_calculator.sig", 0o644),
    ("src/risk/fee_calculator.sml", 0o644),
    ("src/risk/risk_engine.sig", 0o644),
    ("src/risk/risk_engine.sml", 0o644),
    ("src/risk/risk_limits.sig", 0o644),
    ("src/risk/risk_limits.sml", 0o644),
    ("src/risk/self_match.sig", 0o644),
    ("src/risk/self_match.sml", 0o644),
    ("src/risk/trader_state.sig", 0o644),
    ("src/risk/trader_state.sml", 0o644),
    ("src/run.sml", 0o644),
    ("src/sim/avellaneda_stoikov.sig", 0o644),
    ("src/sim/avellaneda_stoikov.sml", 0o644),
    ("src/sim/exchange_sim.sig", 0o644),
    ("src/sim/exchange_sim.sml", 0o644),
    ("src/sim/market_replay.sig", 0o644),
    ("src/sim/market_replay.sml", 0o644),
    ("src/sim/synthetic_trader.sig", 0o644),
    ("src/sim/synthetic_trader.sml", 0o644),
    ("test/check_build.sml", 0o644),
    ("test/property_framework.sig", 0o644),
    ("test/property_framework.sml", 0o644),
    ("test/run_tests.sml", 0o644),
    ("test/test_audit_trail.sml", 0o644),
    ("test/test_book.sml", 0o644),
    ("test/test_bracket.sml", 0o644),
    ("test/test_cli.sml", 0o644),
    ("test/test_core.sml", 0o644),
    ("test/test_engine.sml", 0o644),
    ("test/test_fees.sml", 0o644),
    ("test/test_framework.sig", 0o644),
    ("test/test_framework.sml", 0o644),
    ("test/test_latency.sml", 0o644),
    ("test/test_marketdata.sml", 0o644),
    ("test/test_microprice.sml", 0o644),
    ("test/test_net.sml", 0o644),
    ("test/test_oco.sml", 0o644),
    ("test/test_order_modify.sml", 0o644),
    ("test/test_properties_matching.sml", 0o644),
    ("test/test_properties_rbtree.sml", 0o644),
    ("test/test_protocol.sml", 0o644),
    ("test/test_risk.sml", 0o644),
    ("test/test_sbe.sml", 0o644),
    ("test/test_sim.sml", 0o644),
    ("test/test_stop_orders.sml", 0o644),
    ("test/test_stress.sml", 0o644),
    ("test/test_trailing_stop.sml", 0o644),
    ("tools/generate_tick_dataset.py", 0o644),
    ("tools/heatmap_visualizer.py", 0o755),
    ("tools/market_client.py", 0o644),
    ("tools/package_source.py", 0o644),
    ("tools/test_market_client.py", 0o644),
    ("tools/test_verify_clean_code.py", 0o644),
    ("tools/verify_auction_cli.py", 0o644),
    ("tools/verify_clean_code.py", 0o755),
    ("tools/verify_risk_cli.py", 0o644),
    ("tools/visualize_depth.py", 0o644),
]


def collect():
    paths = [name for name, _ in FILES]
    if paths != sorted(set(paths)):
        raise ValueError("source allowlist must be unique and sorted")
    if (ROOT / ".git").exists():
        tracked = subprocess.check_output(
            ["git", "ls-files", "--stage", "-z"], cwd=ROOT
        ).decode("utf-8")
        observed = {}
        for record in tracked.split("\0"):
            if not record:
                continue
            meta, name = record.split("\t", 1)
            mode, _, stage = meta.split()
            if name.startswith(".github/"):
                continue
            if stage != "0" or mode not in ("100644", "100755"):
                raise ValueError(f"unsupported tracked source mode: {name}")
            observed[name] = int(mode[-3:], 8)
        if observed != dict(FILES):
            raise ValueError("tracked source paths or modes differ from the allowlist")
    data = {}
    for name, mode in FILES:
        rel = PurePosixPath(name)
        if rel.is_absolute() or any(part in (".", "..") for part in rel.parts):
            raise ValueError(f"unsafe archive member: {name}")
        file = ROOT / name
        if any(parent.is_symlink() for parent in (file, *file.parents) if parent != ROOT
               and ROOT in parent.parents) or file.is_symlink():
            raise ValueError(f"symlink is not a source file: {name}")
        info = file.stat()
        if not stat.S_ISREG(info.st_mode) or stat.S_IMODE(info.st_mode) != mode:
            raise ValueError(f"wrong source file type or mode: {name}")
        data[name] = (file.read_bytes(), mode)
    return data


def manifest(data):
    return "".join(f"{hashlib.sha256(raw).hexdigest()}  {name}\n"
                   for name, (raw, _) in sorted(data.items())).encode("ascii")


def main():
    data = collect()
    expected = manifest(data)
    if sys.argv[1:] == ["--verify"]:
        if (ROOT / "MANIFEST.sha256").read_bytes() != expected:
            raise ValueError("source manifest does not match the extracted files")
        print(f"Verified {len(data)} source files and modes")
        return
    if len(sys.argv) != 2:
        raise SystemExit("usage: package_source.py ARCHIVE.tar | --verify")
    output = Path(sys.argv[1])
    data["MANIFEST.sha256"] = (expected, 0o644)
    with tarfile.open(output, "w", format=tarfile.USTAR_FORMAT) as archive:
        for name, (raw, mode) in sorted(data.items()):
            info = tarfile.TarInfo(name)
            info.size = len(raw)
            info.mode = mode
            info.uid = info.gid = info.mtime = 0
            archive.addfile(info, io.BytesIO(raw))
    digest = hashlib.sha256(output.read_bytes()).hexdigest()
    print(f"{len(data)-1} source files, {output.stat().st_size} bytes, SHA256 {digest}")


if __name__ == "__main__":
    main()
