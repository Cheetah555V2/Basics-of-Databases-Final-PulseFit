# Percentiles of a pgbench log (-l). Column 3 is the latency of one transaction in microseconds.
import sys
v = sorted(int(l.split()[2]) / 1000 for l in open(sys.argv[1]) if l.strip())
q = lambda p: v[min(len(v) - 1, int(p * len(v)))]
print(f"n={len(v)} p50={q(.5):.1f} p95={q(.95):.1f} p99={q(.99):.1f} max={v[-1]:.1f} ms")
