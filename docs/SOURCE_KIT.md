# Reproducible local source kit

The local Standard ML call-auction fixture can be exercised without an exchange, broker, credentials or real market traffic. A complete tracked-source allowlist covers 160 files, including every SML compilation unit, signatures, fixtures, tests, build files, supporting tools and documentation. GitHub workflow and Dependabot configuration are excluded. The repository's Markdown identifies its MIT license; there is no separate tracked LICENSE file in the current source, so the archive does not invent one.

From the checkout (MLton, Poly/ML, Python 3 and make installed):

```sh
python3 tools/package_source.py /tmp/governor-source.tar
mkdir /tmp/governor-detached
tar -xf /tmp/governor-source.tar -C /tmp/governor-detached
cd /tmp/governor-detached
sha256sum -c MANIFEST.sha256
python3 tools/package_source.py --verify
make test
make all
python3 tools/verify_auction_cli.py bin/governor
python3 tools/verify_risk_cli.py bin/governor
./bin/governor --risk-receipt
./bin/governor --auction examples/auction_batch.csv
```

The archive binds sorted paths to SHA-256, enforces regular files and their tracked executable modes, and normalizes ownership and timestamps. The package tool cross-checks its allowlist against checkout Git stage-0 paths and modes. It then verifies the archive's source manifest after detaching, including mode checks, without Git. Rebuilding the archive from detached source must be byte-identical to the two original archives; generated binaries and other build outputs are excluded. CI runs the complete Poly/ML suite, compiles a fresh MLton executable inside the extracted tree and checks the installed process against independent expected receipts. This produces an auditable source archive, not a prebuilt distribution or a claim of reproducible binary bytes between toolchains.

The independent receipt verifier compares the exact clearing price, volume, imbalance, each trade's order IDs and quantities, and each surviving order's visible/hidden/cumulative quantities. Its 294 cases include 48 input permutations with same-price orders, mirrored bid/ask iceberg replenishment and the 4096-order accepted boundary. Nine invalid inputs include 4097 orders and malformed, duplicate and oversized inputs. See [auction invariants](AUCTION_INVARIANTS.md) for the clearing semantics; these are bounded synthetic local cases, not live trading or regulatory evidence.
