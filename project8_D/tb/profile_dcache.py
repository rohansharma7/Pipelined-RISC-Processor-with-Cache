"""Run from any directory: python3 -B tb/profile_dcache.py (Icarus + stdlib)."""
import csv
import os
from pathlib import Path
import subprocess
import tempfile

from dcache_workloads import workloads


TB = Path(__file__).resolve().parent
ROOT = TB.parent
METRICS = "cycles retired mem_stalls if_stalls overlap load_use redirects reads writes occupancy_sum peak full blocked_stores drain_slots".split()


class Cache:
    """Atomic demand replay: invalid-first then LRU. Two-way LRU equals !MRU."""
    def __init__(self, swap=False, ways=2):
        self.sets = [[] for _ in range(64//ways)]
        self.victim = None
        self.swap, self.ways = swap, ways

    def access(self, line):
        s = self.sets[line % len(self.sets)]
        hit = line in s
        restore = not hit and self.victim == line
        evicted = None
        if hit:
            s.remove(line)
        else:
            if len(s) == self.ways:
                evicted = s.pop(0)
            if restore:
                self.victim = evicted if self.swap else None
            elif evicted is not None:
                self.victim = evicted
        s.append(line)
        return hit, restore, evicted


def image(path, data):
    path.write_text(data.hex(" "), encoding="ascii")


def profile(path, p, return_output=False, failure_path=None):
    words, initial, expected, trace, demands = p.reference()
    image(path/"inst.hex", b"".join(v.to_bytes(4,"little") for v in words))
    image(path/"data.hex", initial)
    image(path/"expected.hex", expected)
    result = subprocess.run(["vvp","sim"], cwd=path, capture_output=True, text=True, timeout=30)
    if result.returncode or "PASS" not in result.stdout.splitlines():
        if failure_path is not None:
            Path(failure_path).write_text(result.stdout + result.stderr, encoding="utf-8")
        raise RuntimeError(result.stdout[-1500:]+result.stderr)

    events, actual = [], []
    for line in result.stdout.splitlines():
        fields = line.split()
        if line.startswith("R "): actual.append(tuple(int(f,16) for f in fields[1:]))
        if line.startswith("A "): events.append(tuple(int(f,16) for f in fields[1:]))
        if line.startswith("M "): stat = dict(zip(METRICS, map(int, fields[1:]), strict=True))
    actual_demands = [e[:2] for e in events]
    mismatch = None
    for label, observed, expected in (
        ("retirement", actual, trace),
        ("demand", actual_demands, demands),
    ):
        for index in range(max(len(observed), len(expected))):
            got = observed[index] if index < len(observed) else None
            want = expected[index] if index < len(expected) else None
            if got != want:
                mismatch = (label, index, want, got)
                break
        if mismatch is not None:
            break
    if mismatch is not None:
        if failure_path is not None:
            Path(failure_path).write_text(result.stdout, encoding="utf-8")
        label, index, expected, observed = mismatch
        raise ValueError(
            f"first {label} mismatch at index {index}: "
            f"expected {expected!r}, observed {observed!r}"
        )

    # Validate baseline decisions before computing any hypothetical results.
    baseline = Cache()
    for addr, store, hit, restore, insert, discard, evicted in events:
        h, r, old = baseline.access(addr>>4)
        if ((h,r,old is not None and not r,old is not None and r) != (hit,restore,insert,discard)
                or (old is not None and old != evicted)):
            if failure_path is not None:
                Path(failure_path).write_text(result.stdout, encoding="utf-8")
            raise ValueError(f"baseline replay mismatch at {addr:#x}")

    swap, four = Cache(swap=True), Cache(ways=4)
    removed = set()
    sets, offsets, load_off = [0]*32, [0]*4, [0]*4
    names = "loads stores main_hits main_misses victim_hits load_misses store_misses insertions discards reuse swap_misses prevented introduced fourway_misses".split()
    stat.update(dict.fromkeys(names,0))
    for addr, store, hit, restore, insert, discard, evicted in events:
        line = addr>>4
        miss = not (hit or restore)
        # Count each discarded generation at most once, on its next reference.
        if line in removed:
            stat["reuse"] += 1
            removed.remove(line)
        if discard: removed.add(evicted)
        stat["stores" if store else "loads"] += 1
        stat["main_hits" if hit else "main_misses"] += 1
        stat["victim_hits"] += restore
        stat["insertions"] += insert
        stat["discards"] += discard
        offset = (addr>>2)&3
        if not hit:
            sets[line%32] += 1
            offsets[offset] += 1
        if miss:
            stat["store_misses" if store else "load_misses"] += 1
            if not store: load_off[offset] += 1
        sh, sr, _ = swap.access(line)
        sm = not (sh or sr)
        stat["swap_misses"] += sm
        stat["prevented"] += miss and not sm
        stat["introduced"] += sm and not miss
        fh, fr, _ = four.access(line)
        stat["fourway_misses"] += not (fh or fr)
    back = stat["load_misses"]+stat["store_misses"]
    if stat["reads"] != 4*back or stat["retired"] != len(trace):
        if failure_path is not None:
            Path(failure_path).write_text(result.stdout, encoding="utf-8")
        raise ValueError("memory reads or retirements do not reconcile")
    stat.update(cpi=round(stat["cycles"]/len(trace),4), backing_misses=back,
                swap_reduction=back-stat["swap_misses"], avg_occupancy=round(stat["occupancy_sum"]/stat["cycles"],4),
                main_misses_by_set=" ".join(map(str,sets)), main_misses_by_offset=" ".join(map(str,offsets)),
                backing_loads_by_offset=" ".join(map(str,load_off)))
    return (stat, result.stdout) if return_output else stat


def main():
    cases = workloads()
    rows = []
    with tempfile.TemporaryDirectory(dir=ROOT) as temp:
        path = Path(temp)
        for lat, ii in ((4,2),(7,3)):
            subprocess.run(["iverilog","-g2012","-s","dcache_profile",f"-Pdcache_profile.LAT={lat}",
                            f"-Pdcache_profile.II={ii}","-o","sim",TB/"dcache_profile.sv",
                            *sorted((ROOT/"rtl").glob("*.v"))], cwd=path,
                           env={**os.environ,"TMPDIR":temp}, check=True)
            for name, p in cases.items():
                if lat!=4 and name not in ("A-array1536","B-3lines-1sets","C-col24","D-chase","E-burst-read","F-alu-adj"):
                    continue
                try:
                    row = profile(path,p)
                except Exception as exc:
                    raise RuntimeError(f"{name} at {lat}/{ii}") from exc
                rows.append(dict(workload=name,latency=lat,interval=ii,**row))
    with (TB/"dcache_profile.csv").open("w",newline="") as out:
        writer = csv.DictWriter(out,fieldnames=rows[0],lineterminator="\n")
        writer.writeheader()
        writer.writerows(rows)
    print(f"PASS: {len(rows)} runs; all retirements, demand streams, final bytes and baseline cache decisions matched")


if __name__ == "__main__":
    main()
