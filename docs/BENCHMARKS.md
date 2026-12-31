# Local benchmark methodology

Build the native executable and measure the checked-in synthetic matching workload:

```sh
git rev-parse HEAD
mlton -version
make all
./bin/governor --bench 50000
./bin/governor --bench 100000
```

Record the revision, host CPU, operating system, compiler, input count and raw output. Repeat the same workload on the same host and use sufficiently long intervals; compare only like-for-like trials. CI runs 50,000 synthetic orders as an execution sanity check, not a performance threshold.

`Main.runBenchmark` in `src/main.sml` creates an empty BENCH book, then processes descending synthetic order IDs with alternating sides and ten price offsets using FIFO. The timed aggregate includes order construction, immutable matching updates, trade-list length and volume aggregation. It samples `TimeUtil.nowNanoseconds` using `Time.now()` before and after the whole loop; this value has nanosecond units but is not necessarily a monotonic clock or nanosecond-resolution timer. A nonpositive elapsed time is not meaningful. The reported throughput is N / elapsed seconds; mean time per order is elapsed microseconds / N. It does not record per-order timing, transport I/O, persistence, real market events, cache traces, RSS or p99 latency. The separately implemented histogram is not wired into this benchmark.

Prior documentation listed absolute ARM64 and Poly/ML numbers, latency percentiles, RSS and other operation profiles without archived raw samples or a corresponding current workload harness. These are not verified results of the current benchmark. Reproduce on the claimed machine with retained raw output before making numeric comparisons. A tail estimate requires actual individual samples and a stated sampling methodology.

The independently checked call-auction fixture and detached source kit validate exact deterministic outcomes, not throughput. See [source kit](SOURCE_KIT.md) and [auction invariants](AUCTION_INVARIANTS.md).
