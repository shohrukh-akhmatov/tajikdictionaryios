#!/usr/bin/env python3
"""30-day Firebase planning scenarios in USD. See docs/FIREBASE_COST_PLAN.md."""
import argparse
import math


def estimate(dau, matches, turns=18, kb=24, ms=25, viewers=0, viewer_kb=10,
             turn_calls=1, extra_rtdb_mb=0, extra_calls=0):
    """Daily workload, human matches only, decimal network units. Use effective billed instance time."""
    days = 30
    # Both players, server traffic, queue, retries and protocol overhead combined.
    mb = (matches * kb + viewers * viewer_kb) / 1000 + extra_rtdb_mb
    rtdb = days * max(0, mb - 360) / 1000
    # Default database. Two eligibility/profile reads, two block checks,
    # two counter reads, a settlement guard and one spare read per match.
    # Allow one additional read and 0.1 writes per DAU, plus two of each per syncing user.
    sync = dau * 0.02
    reads = matches * 8 + dau + 2 * sync
    writes = matches * 3 + dau * 0.1 + 2 * sync
    deletes = matches  # explicit cleanup of a temporary settlement guard, no TTL
    firestore = days * (0.03 * max(0, reads - 50000) +
                        0.09 * max(0, writes - 20000) +
                        0.01 * max(0, deletes - 20000)) / 100000
    # Two joins, one settlement, one request per move, one challenge per
    # four duelists, one sync per Plus user and an allowance for other calls.
    calls = days * (matches * (3 + turns * turn_calls) + dau * (0.125 + 0.05)
                    + sync + extra_calls)
    seconds = calls * ms / 1000
    compute = (max(0, calls - 2e6) * 0.40 / 1e6 +
               max(0, seconds - 180000) * 0.000024 +
               max(0, seconds * 0.25 - 360000) * 0.0000025)
    return dict(mb=mb, reads=reads, writes=writes, calls=calls, rtdb=rtdb,
                firestore=firestore, compute=compute, total=rtdb + firestore + compute)


def quantity(value):
    number = float(value)
    if not math.isfinite(number) or number < 0:
        raise argparse.ArgumentTypeError("expected a finite nonnegative number")
    return number


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dau", type=quantity, nargs="+", default=[1000, 5000, 10000, 50000])
    parser.add_argument("--matches", type=quantity, help="human matches/day only, excluding offline bot games, default DAU/2")
    parser.add_argument("--turns", type=quantity, default=18)
    parser.add_argument("--kb", type=quantity, default=24, help="total RTDB KB per match")
    parser.add_argument("--ms", type=quantity, default=25, help="billed instance ms per request")
    parser.add_argument("--viewers", type=quantity, default=0, help="spectator sessions/day")
    parser.add_argument("--viewer-kb", type=quantity, default=10)
    parser.add_argument("--extra-rtdb-mb", type=quantity, default=0, help="additional MB/day")
    parser.add_argument("--extra-calls", type=quantity, default=0, help="additional requests/day")
    parser.add_argument("--turn-calls", type=int, choices=[0, 1], default=1,
                        help="0 for a hypothetical rules-only cost comparison")
    args = vars(parser.parse_args())
    scales, override = args.pop("dau"), args.pop("matches")
    print("DAU  human_matches/day  MB/day  reads/day  writes/day  calls/mo  RTDB$  Firestore$  Compute$  Subtotal$")
    for dau in scales:
        matches = dau / 2 if override is None else override
        cost = estimate(dau, matches, **args)
        print(f"{dau:.0f}  {matches:.0f}  {cost['mb']:.2f}  {cost['reads']:.0f}  "
              f"{cost['writes']:.0f}  {cost['calls']:.0f}  {cost['rtdb']:.2f}  "
              f"{cost['firestore']:.2f}  {cost['compute']:.2f}  {cost['total']:.2f}")


if __name__ == "__main__":
    main()
