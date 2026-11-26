#!/usr/bin/env python3
"""Load the CPU in patterns that look interesting in CPU ART.

Each worker is a separate process (Python threads can't use more than one
core because of the GIL). Every 20 ms a worker spins for a share of the time
and sleeps for the rest, so its load follows the chosen pattern smoothly.

Examples:
    python3 scripts/stress.py                          # all cores, rolling wave, 30 s
    python3 scripts/stress.py --pattern pulse          # all cores pulse together (link arcs)
    python3 scripts/stress.py --pattern burst -w 6     # random bursts (orange spikes)
    python3 scripts/stress.py --background -w 4        # efficiency cores only
    python3 scripts/stress.py --duration 0             # run until Ctrl-C
"""

import argparse
import ctypes
import math
import multiprocessing as mp
import os
import random
import signal
import sys
import time

SLICE = 0.02                 # seconds per on/off cycle
QOS_CLASS_BACKGROUND = 0x09  # from <sys/qos.h>

PATTERNS = {
    "steady": "every worker at 100%",
    "wave": "a sine wave rolling across the workers",
    "pulse": "all workers on/off together (correlated: link arcs)",
    "burst": "random short bursts (orange spikes)",
    "ramp": "slowly rising from 0 to 100%",
}


def duty(pattern, t, index, workers, period):
    """Share of each 20 ms slice to spend busy, 0…1."""
    if pattern == "steady":
        return 1.0
    if pattern == "wave":
        phase = 2 * math.pi * index / workers
        return 0.5 + 0.5 * math.sin(2 * math.pi * t / period + phase)
    if pattern == "pulse":
        return 1.0 if (t % period) < period * 0.35 else 0.0
    if pattern == "burst":
        slot = int(t / 0.4)  # a new decision every 0.4 s
        return 1.0 if random.Random(slot * 1000 + index).random() > 0.75 else 0.02
    if pattern == "ramp":
        return min(1.0, t / period)
    raise ValueError(pattern)


def set_background_qos():
    """Background QoS: on Apple Silicon this keeps the process on efficiency cores."""
    libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
    if libc.pthread_set_qos_class_self_np(QOS_CLASS_BACKGROUND, 0) != 0:
        print("warning: could not switch to background QoS", file=sys.stderr)


def worker(index, workers, pattern, period, stop_at, background):
    signal.signal(signal.SIGINT, signal.SIG_IGN)  # the parent handles Ctrl-C
    if background:
        set_background_qos()
    start = time.monotonic()
    counter = 0
    while True:
        now = time.monotonic()
        if stop_at is not None and now >= stop_at:
            return
        share = duty(pattern, now - start, index, workers, period)
        busy_until = now + SLICE * share
        while time.monotonic() < busy_until:
            counter += 1
        rest = SLICE * (1 - share)
        if rest > 0:
            time.sleep(rest)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("-w", "--workers", type=int, default=os.cpu_count(),
                        help=f"number of worker processes (default: {os.cpu_count()}, one per core)")
    parser.add_argument("-p", "--pattern", choices=PATTERNS, default="wave",
                        help="; ".join(f"{k}: {v}" for k, v in PATTERNS.items()))
    parser.add_argument("--period", type=float, default=4.0,
                        help="seconds per wave / pulse cycle, or ramp length (default 4)")
    parser.add_argument("-d", "--duration", type=float, default=30.0,
                        help="seconds to run, 0 = until Ctrl-C (default 30)")
    parser.add_argument("--background", action="store_true",
                        help="run at background QoS, which keeps the work on efficiency cores")
    args = parser.parse_args()

    if args.workers < 1 or args.period <= 0 or args.duration < 0:
        parser.error("workers must be ≥ 1, period > 0 and duration ≥ 0")

    stop_at = time.monotonic() + args.duration if args.duration > 0 else None
    print(f"{args.workers} workers · pattern {args.pattern} · period {args.period:g} s · "
          f"{'until Ctrl-C' if stop_at is None else f'{args.duration:g} s'}"
          f"{' · background QoS (E cores)' if args.background else ''}")

    processes = [
        mp.Process(target=worker, args=(i, args.workers, args.pattern, args.period, stop_at, args.background))
        for i in range(args.workers)
    ]
    for process in processes:
        process.start()
    try:
        for process in processes:
            process.join()
    except KeyboardInterrupt:
        print("\nstopping…")
        for process in processes:
            process.terminate()
        for process in processes:
            process.join()
    print("done")


if __name__ == "__main__":
    main()
