"""Compare enabled and blocking D-cache progression workloads."""
import os
from pathlib import Path
import subprocess
import tempfile


TB = Path(__file__).resolve().parent
ROOT = TB.parent
TOP = "dcache_progress_hart_tb"
WORKLOADS = (
    "independent-addi",
    "independent-alu-logic",
    "immediate-dependent-alu",
    "dependent-alu-chain",
    "dependent-branch",
    "independent-taken-branch",
    "independent-not-taken-branch",
    "jump-correct-path",
    "active-refill-misprediction",
    "long-nonmemory-sequence",
)
EXPECTED_PCS = {
    0: [0, 4, 8, 12, 16, 20, 24],
    1: [0, 4, 8, 12, 16, 20, 24, 28, 32],
    2: [0, 4, 8, 12],
    3: [0, 4, 8, 12, 16, 20, 24, 28],
    4: [0, 4, 8, 16, 20],
    5: [0, 4, 8, 12, 16, 24, 28],
    6: [0, 4, 8, 12, 16, 20, 24, 28],
    7: [0, 4, 8, 16, 20],
    8: [0, 4, 8, 16, 20],
    9: list(range(0, 60, 4)),
}


def run_configuration(enable, latency, interval):
    with tempfile.TemporaryDirectory(dir=ROOT) as temp:
        sim = Path(temp) / "sim"
        subprocess.run(
            [
                "iverilog", "-g2012", "-s", TOP,
                f"-P{TOP}.ENABLE={enable}",
                f"-P{TOP}.LAT={latency}",
                f"-P{TOP}.II={interval}",
                "-o", str(sim), TB / f"{TOP}.sv",
                *sorted((ROOT / "rtl").glob("*.v")),
            ],
            cwd=temp,
            env={**os.environ, "TMPDIR": temp},
            check=True,
        )
        result = subprocess.run(
            ["vvp", str(sim)], cwd=temp, capture_output=True,
            text=True, timeout=60, check=True,
        )

    if f"PASS: Stage 4 progression suite ENABLE={enable} LAT={latency} II={interval}" not in result.stdout:
        raise RuntimeError("progression test did not complete successfully")

    cases = {}
    for line in result.stdout.splitlines():
        fields = line.split()
        if not fields:
            continue
        record = fields[0]
        if record in {"RET", "MEM", "ARCH", "FILL", "RESULT"}:
            key = tuple(map(int, fields[1:3]))
            cases.setdefault(key, {}).setdefault(record, []).append(fields[3:])
    if len(cases) != 40:
        raise RuntimeError(f"expected 40 cases, found {len(cases)}")
    return cases, result.stdout


def result_metrics(case):
    fields = case["RESULT"][0]
    return {name: int(value) for name, value in (field.split("=", 1) for field in fields)}


def validate_case(workload, offset, case, enable):
    key = (workload, offset)
    if len(case.get("RESULT", [])) != 1 or len(case.get("ARCH", [])) != 1:
        raise RuntimeError(f"missing result or final state for {key}")
    result = result_metrics(case)
    pcs = [int(row[0], 16) for row in case.get("RET", [])]
    expected_pcs = EXPECTED_PCS[workload]
    if pcs != expected_pcs:
        raise RuntimeError(f"unexpected retirement PCs for {key}: {pcs}")
    if result["retired"] != len(expected_pcs):
        raise RuntimeError(f"retirement count mismatch for {key}")
    if result["early"] != enable or result["reads"] != 4 or result["responses"] != 4 or result["writes"] != 0:
        raise RuntimeError(f"transaction-count mismatch for {key}: {result}")
    if result["latency"] <= 0 or result["cycles"] <= 0:
        raise RuntimeError(f"invalid timing metrics for {key}")
    if result["ifetch"] != 0:
        raise RuntimeError(f"warmed instruction cache exposed a fetch stall for {key}")
    if workload in (2, 3, 4) and result["loaduse"] == 0:
        raise RuntimeError(f"dependent workload missed its load-use stall for {key}")
    if workload in (4, 5, 7, 8) and result["redirects_bg"] == 0 and offset < 3 and enable:
        raise RuntimeError(f"expected redirect during active refill for {key}")
    if workload == 6 and result["redirects_bg"] != 0:
        raise RuntimeError(f"not-taken branch redirected for {key}")
    return result


def compare_modes(disabled, enabled, latency, interval):
    rows = []
    for workload in range(len(WORKLOADS)):
        for offset in range(4):
            key = (workload, offset)
            blocking_case = disabled[key]
            early_case = enabled[key]
            for record in ("RET", "MEM", "ARCH", "FILL"):
                if blocking_case.get(record, []) != early_case.get(record, []):
                    raise RuntimeError(f"{record} differs between modes for {key}")
            baseline = validate_case(workload, offset, blocking_case, 0)
            optimized = validate_case(workload, offset, early_case, 1)
            rows.append({
                "name": WORKLOADS[workload],
                "offset": offset,
                "disabled": baseline,
                "enabled": optimized,
                "gross": baseline["latency"] - optimized["latency"],
                "net": baseline["cycles"] - optimized["cycles"],
            })
    return rows


def print_primary_table(rows):
    print("workload | word | disabled cycles | enabled cycles | retired | gross response savings | net cycles saved | younger retired during refill")
    for row in rows:
        base, early = row["disabled"], row["enabled"]
        print(
            f'{row["name"]} | {row["offset"]} | {base["cycles"]} | '
            f'{early["cycles"]} | {early["retired"]} | {row["gross"]} | '
            f'{row["net"]} | {early["younger_bg"]}'
        )


def print_activity(cases, keys, label):
    print(f"ACTIVITY {label}: workload word bg_cycles EX/MEM MEM/WB loaduse memstall original_retired younger_retired branch_resolutions redirects IFetch")
    for workload, offset in keys:
        metrics = result_metrics(cases[(workload, offset)])
        print(
            f'{WORKLOADS[workload]} {offset} {metrics["bg"]} '
            f'{metrics["exmem"]} {metrics["memwb"]} {metrics["loaduse"]} '
            f'{metrics["memstall"]} {metrics["original_bg"]} '
            f'{metrics["younger_bg"]} {metrics["branch_bg"]} '
            f'{metrics["redirects_bg"]} {metrics["ifetch"]}'
        )


def main():
    reports = {}
    outputs = {}
    for latency, interval in ((4, 2), (7, 3)):
        for enable in (0, 1):
            cases, output = run_configuration(enable, latency, interval)
            for workload in range(len(WORKLOADS)):
                for offset in range(4):
                    validate_case(workload, offset, cases[(workload, offset)], enable)
            reports[(latency, interval, enable)] = cases
            outputs[(latency, interval, enable)] = output
            print(
                f"PASS: {len(cases)} cases ENABLE={enable} LAT={latency} II={interval}"
            )
        rows = compare_modes(
            reports[(latency, interval, 0)],
            reports[(latency, interval, 1)],
            latency,
            interval,
        )
        if (latency, interval) == (4, 2):
            print_primary_table(rows)
            print_activity(
                reports[(latency, interval, 1)],
                ((0, 0), (0, 1), (0, 2), (0, 3), (2, 0), (3, 0), (4, 0), (6, 0), (7, 0), (8, 0), (9, 0)),
                "enabled LAT=4 II=2",
            )
            print("TRACE SAMPLE: enabled ADDI workload, word 0")
            for line in outputs[(latency, interval, 1)].splitlines():
                if line.startswith(("TRACE ", "ADV_EXMEM ", "ADV_MEMWB ")):
                    print(line)
        else:
            gross = [row["gross"] for row in rows]
            net = [row["net"] for row in rows]
            equality_count = sum(row["gross"] == row["net"] for row in rows)
            maximum_lost_overlap = max(row["gross"] - row["net"] for row in rows)
            print(
                f"PASS: LAT={latency} II={interval}; "
                f"gross response savings {min(gross)}..{max(gross)} cycles, "
                f"net cycles saved {min(net)}..{max(net)}, "
                f"net equals gross in {equality_count}/{len(rows)} cases, "
                f"maximum savings hidden by overlap/recovery {maximum_lost_overlap} cycles"
            )
            print_activity(
                reports[(latency, interval, 1)],
                ((0, 0), (8, 0), (8, 3), (9, 0)),
                f"enabled LAT={latency} II={interval}",
            )
        print(
            f"PASS: enabled/disabled architectural traces, final registers, "
            f"refill contents, and backing transactions match at {latency}/{interval}"
        )


if __name__ == "__main__":
    main()
