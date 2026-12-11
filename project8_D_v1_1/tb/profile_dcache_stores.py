"""Compare all store-containing D-cache profiles in both early-restart modes."""
import csv
import os
from pathlib import Path
import subprocess
import tempfile

from profile_dcache import profile
from dcache_workloads import workloads


TB = Path(__file__).resolve().parent
ROOT = TB.parent
SENSITIVITY_WORKLOADS = {
    "A-array1536", "B-3lines-1sets", "C-col24",
    "D-chase", "E-burst-read", "F-alu-adj",
}
P_FIELDS = (
    "backing_load_misses", "early_completions",
    "early_offset0", "early_offset1", "early_offset2", "early_offset3",
    "miss_response_cycles", "background_after_early", "younger_load_wait_cycles",
    "nonmem_exmem_background", "nonmem_memwb_background",
    "retired_background", "original_retired_background",
    "younger_retired_background", "branches_background",
    "redirects_background", "ifetch_stalls", "load_use_stalls",
)
Q_FIELDS = (
    "store_demands", "store_accepts", "store_completions", "store_enqueues",
    "younger_store_wait_cycles", "fifo_full_block_cycles",
    "refill_store_delay_cycles", "store_fifo_peak", "fifo_count_at_halt",
    "fifo_head_at_halt", "fifo_tail_at_halt",
)
CSV_FIELDS = (
    "workload", "latency", "interval", "mode", "cycles", "retired", "cpi",
    "mem_stalls", "if_stalls", "load_use", "redirects", "reads_at_halt",
    "writes_at_halt", "backing_reads_after_drain", "backing_writes_after_drain",
    "loads", "stores", "main_hits", "main_misses", "victim_hits",
    "load_misses", "store_misses", "backing_load_misses",
    "early_completions", "background_after_early", "ifetch_stalls",
    "load_use_stalls",
    "early_offset0", "early_offset1", "early_offset2", "early_offset3",
    "miss_response_cycles", "gross_response_savings",
    "net_execution_cycle_savings", "younger_load_wait_cycles",
    "younger_store_wait_cycles", "fifo_full_block_cycles",
    "refill_store_delay_cycles", "nonmem_exmem_background",
    "nonmem_memwb_background", "retired_background",
    "original_retired_background", "younger_retired_background",
    "branches_background", "redirects_background", "store_accepts",
    "store_completions", "store_enqueues", "store_fifo_peak",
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
            "-Pdcache_profile.STORE_METRICS_ENABLE=1",
            "-Pdcache_profile.STORE_TRACE_ENABLE=1",
            "-o", "sim", TB / "dcache_profile.sv",
            *sorted((ROOT / "rtl").glob("*.v")),
        ],
        cwd=path,
        env={**os.environ, "TMPDIR": str(path)},
        check=True,
    )


def numeric_record(output, prefix, names):
    records = [line.split() for line in output.splitlines() if line.startswith(prefix + " ")]
    if len(records) != 1:
        raise RuntimeError(f"expected one {prefix} record, found {len(records)}")
    return dict(zip(names, map(int, records[0][1:]), strict=True))


def named_record(output, prefix):
    records = [line.split()[1:] for line in output.splitlines() if line.startswith(prefix + " ")]
    if len(records) != 1:
        raise RuntimeError(f"expected one {prefix} record, found {len(records)}")
    return {
        key: int(value)
        for key, value in (field.split("=", 1) for field in records[0])
    }


def trace_rows(output, prefix):
    return [line.split()[1:] for line in output.splitlines() if line.startswith(prefix + " ")]


def run_profile(path, name, program, latency, interval, enable):
    failure_path = TB / f"stage6_failure_{latency}_{interval}_{enable}_{name}.log"
    stats, output = profile(path, program, return_output=True, failure_path=failure_path)
    if failure_path.exists():
        failure_path.unlink()
    extra = numeric_record(output, "P", P_FIELDS)
    stores = numeric_record(output, "Q", Q_FIELDS)
    drained = named_record(output, "Q_POST")
    if stats["stores"] == 0:
        raise RuntimeError(f"{name} was incorrectly selected as a store-containing workload")
    if stats["stores"] != stores["store_demands"]:
        raise RuntimeError(f"{name} store demand accounting differs from reference")
    for metric in ("store_accepts", "store_completions", "store_enqueues"):
        if stores[metric] != stats["stores"]:
            raise RuntimeError(f"{name} has {stores[metric]} {metric} for {stats['stores']} stores")
    if drained["fifo_count"] != 0:
        raise RuntimeError(f"{name} ended with a nonempty store FIFO")
    if drained["backing_writes"] != stats["stores"]:
        raise RuntimeError(f"{name} did not drain one backing write per store")
    enqueues = trace_rows(output, "ENQ")
    writes = trace_rows(output, "W")
    if [(row[0], row[1]) for row in enqueues] != [
        (row[1], row[2]) for row in writes
    ]:
        raise RuntimeError(f"{name} backing writes did not drain in FIFO enqueue order")
    if len(enqueues) != stats["stores"]:
        raise RuntimeError(f"{name} store enqueue trace count differs")
    if extra["backing_load_misses"] != stats["load_misses"]:
        raise RuntimeError(f"{name} backing load misses differ from demand replay")
    if extra["early_completions"] != (stats["load_misses"] if enable else 0):
        raise RuntimeError(f"{name} early load completion count is incorrect")
    early_offsets = tuple(extra[f"early_offset{offset}"] for offset in range(4))
    expected_offsets = (
        tuple(map(int, stats["backing_loads_by_offset"].split()))
        if enable else (0, 0, 0, 0)
    )
    if early_offsets != expected_offsets:
        raise RuntimeError(f"{name} early load offset distribution differs")
    if stats["reads"] != 4 * (stats["load_misses"] + stats["store_misses"]):
        raise RuntimeError(f"{name} backing refill-read count does not reconcile")
    return stats, extra, stores, drained, output


def compare_modes(name, disabled, enabled):
    d_stats, d_extra, d_stores, d_drained, d_output = disabled
    e_stats, e_extra, e_stores, e_drained, e_output = enabled

    def fail(message):
        safe_name = name.replace("/", "_")
        (TB / f"stage6_failure_compare_{safe_name}_disabled.log").write_text(
            d_output, encoding="utf-8"
        )
        (TB / f"stage6_failure_compare_{safe_name}_enabled.log").write_text(
            e_output, encoding="utf-8"
        )
        raise RuntimeError(message)

    for prefix in ("R", "A"):
        if trace_rows(d_output, prefix) != trace_rows(e_output, prefix):
            fail(f"{name} {prefix} architectural/demand trace differs")
    for prefix in ("BR", "W"):
        d_rows, e_rows = trace_rows(d_output, prefix), trace_rows(e_output, prefix)
        if [row[1:] for row in d_rows] != [row[1:] for row in e_rows]:
            fail(f"{name} backing {prefix} address/data order differs")
    def backing_sequence(output):
        return [
            (line.split()[0], tuple(line.split()[2:]))
            for line in output.splitlines()
            if line.startswith(("BR ", "W "))
        ]
    disabled_backing_sequence = backing_sequence(d_output)
    enabled_backing_sequence = backing_sequence(e_output)
    if disabled_backing_sequence != enabled_backing_sequence:
        fail(f"{name} backing read/write transaction order differs")
    for prefix in ("ENQ",):
        if trace_rows(d_output, prefix) != trace_rows(e_output, prefix):
            fail(f"{name} store FIFO enqueue sequence differs")
    for key in (
        "loads", "stores", "main_hits", "main_misses", "victim_hits",
        "load_misses", "store_misses", "insertions", "discards", "reuse",
        "backing_misses", "swap_misses", "prevented", "introduced",
        "fourway_misses", "main_misses_by_set", "main_misses_by_offset",
        "backing_loads_by_offset",
    ):
        if d_stats[key] != e_stats[key]:
            fail(f"{name} cache/demand metric {key} differs between modes")
    if d_stats["retired"] != e_stats["retired"]:
        fail(f"{name} retired instruction count differs between modes")
    if d_drained["backing_writes"] != e_drained["backing_writes"] or \
            d_drained["backing_reads"] != e_drained["backing_reads"]:
        fail(f"{name} drained backing transaction count differs")
    gross = d_extra["miss_response_cycles"] - e_extra["miss_response_cycles"]
    net = d_stats["cycles"] - e_stats["cycles"]
    return gross, net


def main():
    programs = workloads()
    references = {name: p.reference() for name, p in programs.items()}
    store_workloads = {
        name for name, reference in references.items()
        if any(store for _, store in reference[4])
    }
    if len(store_workloads) != 11:
        raise RuntimeError(f"expected 11 store-containing workloads, found {len(store_workloads)}")
    sensitivity = store_workloads & SENSITIVITY_WORKLOADS
    if sensitivity != {"A-array1536", "E-burst-read"}:
        raise RuntimeError(f"unexpected store-containing sensitivity set: {sorted(sensitivity)}")

    configurations = (
        (4, 2, sorted(store_workloads)),
        (7, 3, sorted(sensitivity)),
    )
    output_rows = {0: [], 1: []}
    for latency, interval, names in configurations:
        reports = {}
        with tempfile.TemporaryDirectory(dir=ROOT) as temp:
            path = Path(temp)
            for enable in (0, 1):
                compile_profile(path, latency, interval, enable)
                reports[enable] = {}
                for name in names:
                    reports[enable][name] = run_profile(
                        path, name, programs[name], latency, interval, enable
                    )

            for name in names:
                disabled, enabled = reports[0][name], reports[1][name]
                gross, net = compare_modes(name, disabled, enabled)
                for mode, result in ((0, disabled), (1, enabled)):
                    stats, extra, stores, drained, _ = result
                    row = {
                        "workload": name,
                        "latency": latency,
                        "interval": interval,
                        "mode": "enabled" if mode else "disabled",
                        "cycles": stats["cycles"],
                        "retired": stats["retired"],
                        "cpi": stats["cpi"],
                        "mem_stalls": stats["mem_stalls"],
                        "if_stalls": stats["if_stalls"],
                        "load_use": stats["load_use"],
                        "redirects": stats["redirects"],
                        "reads_at_halt": stats["reads"],
                        "writes_at_halt": stats["writes"],
                        "backing_reads_after_drain": drained["backing_reads"],
                        "backing_writes_after_drain": drained["backing_writes"],
                        "loads": stats["loads"],
                        "stores": stats["stores"],
                        "main_hits": stats["main_hits"],
                        "main_misses": stats["main_misses"],
                        "victim_hits": stats["victim_hits"],
                        "load_misses": stats["load_misses"],
                        "store_misses": stats["store_misses"],
                        "gross_response_savings": gross,
                        "net_execution_cycle_savings": net,
                        "backing_loads_by_offset": stats["backing_loads_by_offset"],
                    }
                    row.update(extra)
                    row.update({
                        "younger_store_wait_cycles": stores["younger_store_wait_cycles"],
                        "fifo_full_block_cycles": stores["fifo_full_block_cycles"],
                        "refill_store_delay_cycles": stores["refill_store_delay_cycles"],
                        "store_accepts": stores["store_accepts"],
                        "store_completions": stores["store_completions"],
                        "store_enqueues": stores["store_enqueues"],
                        "store_fifo_peak": stores["store_fifo_peak"],
                    })
                    output_rows[mode].append(row)
                d_stats, e_stats = disabled[0], enabled[0]
                d_stores, e_stores = disabled[2], enabled[2]
                print(
                    f"{latency}/{interval} {name}: retired={e_stats['retired']}, "
                    f"cycles={d_stats['cycles']}/{e_stats['cycles']}, "
                    f"CPI={d_stats['cpi']}/{e_stats['cpi']}, "
                    f"load/store misses={e_stats['load_misses']}/{e_stats['store_misses']}, "
                    f"gross/net={gross}/{net}, "
                    f"younger-store waits={e_stores['younger_store_wait_cycles']}, "
                    f"FIFO-full={e_stores['fifo_full_block_cycles']}, "
                    f"refill delay={e_stores['refill_store_delay_cycles']}"
                )

        print(
            f"PASS: {len(names)} store-containing workloads at {latency}/{interval}; "
            "retirement/demand traces, cache decisions, backing writes, and drained memory match"
        )
        for enable in (0, 1):
            selected = [
                row for row in output_rows[enable]
                if row["latency"] == latency and row["interval"] == interval
            ]
            weighted_cpi = sum(row["cycles"] for row in selected) / sum(row["retired"] for row in selected)
            print(f"weighted CPI {latency}/{interval} D-cache early={enable}: {weighted_cpi:.4f}")

    for enable, mode in ((0, "disabled"), (1, "enabled")):
        destination = TB / f"dcache_profile_stores_{mode}.csv"
        with destination.open("w", newline="") as output:
            writer = csv.DictWriter(output, fieldnames=CSV_FIELDS, lineterminator="\n")
            writer.writeheader()
            writer.writerows(output_rows[enable])
        print(f"Wrote {len(output_rows[enable])} rows to {destination.name}")


if __name__ == "__main__":
    main()
