"""Profile demand-trace-confirmed store-free workloads in both D-cache modes."""
import csv
import os
from pathlib import Path
import subprocess
import tempfile

from profile_dcache import profile
from dcache_workloads import workloads


TB = Path(__file__).resolve().parent
ROOT = TB.parent
P_FIELDS = (
    "backing_load_misses", "early_completions",
    "early_offset0", "early_offset1", "early_offset2", "early_offset3",
    "miss_response_cycles", "background_after_early", "younger_wait_cycles",
    "nonmem_exmem_background", "nonmem_memwb_background",
    "retired_background", "original_retired_background",
    "younger_retired_background", "branches_background",
    "redirects_background", "ifetch_stalls", "load_use_stalls",
)
SENSITIVITY_CANDIDATES = {
    "B-3lines-1sets", "B-3lines-4sets", "C-col24",
    "D-chase", "F-load-adj", "F-branch-adj",
}
CACHE_KEYS = (
    "loads", "stores", "main_hits", "main_misses", "victim_hits",
    "load_misses", "store_misses", "insertions", "discards", "reuse",
    "backing_misses", "swap_misses", "prevented", "introduced",
    "fourway_misses", "reads", "writes", "main_misses_by_set",
    "main_misses_by_offset", "backing_loads_by_offset",
)
CSV_FIELDS = (
    "workload", "latency", "interval", "cycles", "retired", "cpi",
    "mem_stalls", "if_stalls", "load_use", "redirects", "reads", "writes",
    "backing_load_misses", "early_completions",
    "early_offset0", "early_offset1", "early_offset2", "early_offset3",
    "miss_response_cycles", "background_after_early", "younger_wait_cycles",
    "nonmem_exmem_background", "nonmem_memwb_background",
    "retired_background", "original_retired_background",
    "younger_retired_background", "branches_background",
    "redirects_background", "ifetch_stalls", "load_use_stalls",
    "main_hits", "main_misses", "victim_hits", "load_misses",
    "store_misses", "insertions", "discards", "backing_misses",
    "main_misses_by_set", "main_misses_by_offset",
    "backing_loads_by_offset",
)


def compile_profile(path, latency, interval, enable):
    subprocess.run(
        [
            "iverilog", "-g2012", "-s", "dcache_profile",
            f"-Pdcache_profile.LAT={latency}",
            f"-Pdcache_profile.II={interval}",
            f"-Pdcache_profile.DCACHE_EARLY_RESTART_ENABLE={enable}",
            "-Pdcache_profile.LOADONLY_METRICS_ENABLE=1",
            "-o", "sim", TB / "dcache_profile.sv",
            *sorted((ROOT / "rtl").glob("*.v")),
        ],
        cwd=path,
        env={**os.environ, "TMPDIR": str(path)},
        check=True,
    )


def extra_metrics(output):
    records = [line.split() for line in output.splitlines() if line.startswith("P ")]
    if len(records) != 1:
        raise RuntimeError(f"expected one profiling-metric record, found {len(records)}")
    return dict(zip(P_FIELDS, map(int, records[0][1:]), strict=True))


def trace_records(output, prefix):
    return [line for line in output.splitlines() if line.startswith(prefix + " ")]


def main():
    cases = workloads()
    demand_sequences = {name: p.reference()[4] for name, p in cases.items()}
    store_free = {
        name for name, demands in demand_sequences.items()
        if all(not store for _, store in demands)
    }
    if len(store_free) != 20:
        raise RuntimeError(f"expected 20 trace-confirmed load-only workloads, found {len(store_free)}")

    configurations = (
        (4, 2, sorted(store_free)),
        (7, 3, sorted(store_free & SENSITIVITY_CANDIDATES)),
    )
    rows = {0: [], 1: []}
    for latency, interval, names in configurations:
        reports = {}
        with tempfile.TemporaryDirectory(dir=ROOT) as temp:
            path = Path(temp)
            for enable in (0, 1):
                compile_profile(path, latency, interval, enable)
                reports[enable] = {}
                for name in names:
                    stats, output = profile(path, cases[name], return_output=True)
                    extra = extra_metrics(output)
                    if stats["stores"] != 0 or stats["writes"] != 0:
                        raise RuntimeError(f"{name} unexpectedly issued a store in profiling")
                    if extra["backing_load_misses"] != stats["load_misses"]:
                        raise RuntimeError(f"{name} backing-miss count did not match demand replay")
                    if stats["reads"] != 4 * stats["load_misses"]:
                        raise RuntimeError(f"{name} backing-read count did not reconcile")
                    offsets = tuple(map(int, stats["backing_loads_by_offset"].split()))
                    early_offsets = tuple(extra[f"early_offset{offset}"] for offset in range(4))
                    if early_offsets != (offsets if enable else (0, 0, 0, 0)):
                        raise RuntimeError(f"{name} early completion offset distribution differs")
                    if extra["early_completions"] != (stats["load_misses"] if enable else 0):
                        raise RuntimeError(f"{name} early completion count differs from backing misses")
                    reports[enable][name] = (stats, extra, output)

            for name in names:
                disabled, enabled = reports[0][name], reports[1][name]
                for prefix in ("R", "A"):
                    if trace_records(disabled[2], prefix) != trace_records(enabled[2], prefix):
                        raise RuntimeError(f"{name} {prefix} trace differs between modes")
                for key in CACHE_KEYS:
                    if disabled[0][key] != enabled[0][key]:
                        raise RuntimeError(f"{name} cache/demand metric {key} differs between modes")
                if disabled[0]["retired"] != enabled[0]["retired"]:
                    raise RuntimeError(f"{name} retirement count differs between modes")
                if disabled[1]["younger_wait_cycles"] != 0:
                    raise RuntimeError(f"{name} blocking mode counted an early-refill younger wait")
                if enabled[1]["miss_response_cycles"] > disabled[1]["miss_response_cycles"]:
                    raise RuntimeError(f"{name} early restart increased aggregate miss response latency")

                for enable in (0, 1):
                    stats, extra, _ = reports[enable][name]
                    row = {
                        "workload": name,
                        "latency": latency,
                        "interval": interval,
                        "cycles": stats["cycles"],
                        "retired": stats["retired"],
                        "cpi": stats["cpi"],
                        "mem_stalls": stats["mem_stalls"],
                        "if_stalls": stats["if_stalls"],
                        "load_use": stats["load_use"],
                        "redirects": stats["redirects"],
                        "reads": stats["reads"],
                        "writes": stats["writes"],
                        **extra,
                        **{key: stats[key] for key in (
                            "main_hits", "main_misses", "victim_hits",
                            "load_misses", "store_misses", "insertions",
                            "discards", "backing_misses",
                            "main_misses_by_set", "main_misses_by_offset",
                            "backing_loads_by_offset",
                        )},
                    }
                    rows[enable].append(row)

                base_stats, base_extra, _ = disabled
                early_stats, early_extra, _ = enabled
                gross = base_extra["miss_response_cycles"] - early_extra["miss_response_cycles"]
                net = base_stats["cycles"] - early_stats["cycles"]
                print(
                    f"{latency}/{interval} {name}: backing misses={base_stats['load_misses']}, "
                    f"gross response savings={gross}, net cycles saved={net}, "
                    f"early waits={early_extra['younger_wait_cycles']}, "
                    f"enabled cycles={early_stats['cycles']}/{base_stats['cycles']}"
                )

        print(
            f"PASS: {len(names)} load-only workloads at {latency}/{interval}; "
            "retirement/demand traces, final bytes, cache decisions, and transactions match"
        )
        for enable in (0, 1):
            selected = [row for row in rows[enable] if row["latency"] == latency]
            weighted_cpi = sum(row["cycles"] for row in selected) / sum(row["retired"] for row in selected)
            print(f"weighted CPI {latency}/{interval} D-cache early={enable}: {weighted_cpi:.4f}")

    for enable, mode in ((0, "disabled"), (1, "enabled")):
        destination = TB / f"dcache_profile_loadonly_{mode}.csv"
        with destination.open("w", newline="") as output:
            writer = csv.DictWriter(output, fieldnames=CSV_FIELDS, lineterminator="\n")
            writer.writeheader()
            writer.writerows(rows[enable])
        print(f"Wrote {len(rows[enable])} rows to {destination.name}")


if __name__ == "__main__":
    main()
