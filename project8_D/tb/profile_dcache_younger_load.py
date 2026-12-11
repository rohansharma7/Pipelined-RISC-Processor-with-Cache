"""Compare directed younger-load interlock workloads in both D-cache modes."""
import os
from pathlib import Path
import subprocess
import tempfile


TB = Path(__file__).resolve().parent
ROOT = TB.parent
TOP = "dcache_younger_load_hart_tb"
WORKLOADS = (
    "back-to-back-independent",
    "back-to-back-dependent",
    "pointer-chase",
    "same-line-repeat",
    "cross-line",
    "conflicting-sets",
    "one-ALU-gap",
    "two-ALU-gap",
    "three-ALU-gap",
    "four-ALU-gap",
    "dependent-ALU",
    "dependent-branch",
    "subword-after-load",
    "consecutive-misses",
)


def parse_output(output):
    cases = {}
    for line in output.splitlines():
        fields = line.split()
        if not fields or fields[0] not in {"RET", "MEM", "REQ", "ARCH", "RESULT"}:
            continue
        key = tuple(map(int, fields[1:3]))
        if key[0] >= len(WORKLOADS):
            continue
        cases.setdefault(key, {}).setdefault(fields[0], []).append(fields[3:])
    return cases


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
            text=True, timeout=90,
        )
    if result.returncode:
        raise RuntimeError(result.stdout[-3000:] + result.stderr[-1000:])
    marker = f"PASS: Stage 5 younger-load hart suite ENABLE={enable} LAT={latency} II={interval}"
    if marker not in result.stdout:
        raise RuntimeError("Stage 5 hart suite did not report completion")
    cases = parse_output(result.stdout)
    if len(cases) != len(WORKLOADS) * 4:
        raise RuntimeError(f"expected 56 cases, found {len(cases)}")
    if enable and "RESET_WAIT_PASS accepted_before=1 completed_before=1" not in result.stdout:
        raise RuntimeError("reset-during-younger-load-wait check did not run")
    return cases, result.stdout


def result_metrics(case):
    fields = case["RESULT"][0]
    return {
        name: int(value)
        for name, value in (field.split("=", 1) for field in fields)
    }


def expected_counts(workload):
    loads = (2, 2, 3, 2, 2, 3, 2, 2, 2, 2, 2, 2, 5, 3)[workload]
    refills = (3 if workload in (2, 13) else 1 if workload == 3 else 2)
    return loads, refills * 4


def validate_case(workload, offset, case, enable):
    key = (workload, offset)
    if len(case.get("RESULT", [])) != 1 or len(case.get("ARCH", [])) != 1:
        raise RuntimeError(f"missing result or architectural state for {key}")
    result = result_metrics(case)
    loads, reads = expected_counts(workload)
    if result["accepts"] != loads or result["completes"] != loads:
        raise RuntimeError(f"transaction-count mismatch for {key}: {result}")
    if result["early"] != (expected_counts(workload)[1] // 4 if enable else 0):
        raise RuntimeError(f"early-completion count mismatch for {key}: {result}")
    if result["reads"] != reads or result["responses"] != reads or result["writes"] != 0:
        raise RuntimeError(f"backing-memory transaction mismatch for {key}: {result}")
    if result["retired"] != len(case.get("RET", [])):
        raise RuntimeError(f"retirement count mismatch for {key}")
    if result["total"] < result["cycles"] or result["cycles"] <= 0:
        raise RuntimeError(f"invalid execution timing for {key}: {result}")
    if result["ifetch"] != 0:
        raise RuntimeError(f"warmed instruction cache exposed a fetch stall for {key}")
    if workload in (10, 11) and result["loaduse"] == 0:
        raise RuntimeError(f"dependent load/branch missed its load-use hazard for {key}")
    if result["wait"] > result["bg"]:
        raise RuntimeError(f"younger-load wait exceeded background-refill cycles for {key}")
    if enable and workload == 0 and offset < 3 and result["wait"] == 0:
        raise RuntimeError(f"younger load did not wait for the active refill in {key}")
    if enable and result["wait"] and result["early"] == 0:
        raise RuntimeError(f"younger load waited without an early completion in {key}")
    return result


def compare_modes(disabled, enabled):
    rows = []
    for workload in range(len(WORKLOADS)):
        for offset in range(4):
            key = (workload, offset)
            base, early = disabled[key], enabled[key]
            for record in ("RET", "MEM", "ARCH"):
                if base.get(record, []) != early.get(record, []):
                    raise RuntimeError(f"{record} differs between modes for {key}")
            base_req = [row[1:] for row in base.get("REQ", [])]
            early_req = [row[1:] for row in early.get("REQ", [])]
            if base_req != early_req:
                raise RuntimeError(f"accepted processor demand sequence differs for {key}")
            base_metrics = validate_case(workload, offset, base, 0)
            early_metrics = validate_case(workload, offset, early, 1)
            for metric in ("retired", "accepts", "completes", "reads", "responses", "writes"):
                if base_metrics[metric] != early_metrics[metric]:
                    raise RuntimeError(f"{metric} differs between modes for {key}")
            rows.append({
                "workload": WORKLOADS[workload],
                "offset": offset,
                "disabled_cycles": base_metrics["cycles"],
                "enabled_cycles": early_metrics["cycles"],
                "retired": early_metrics["retired"],
                "net_cycles_saved": base_metrics["cycles"] - early_metrics["cycles"],
                "younger_wait_cycles": early_metrics["wait"],
                "younger_retired_in_refill": early_metrics["younger_retired"],
            })
    return rows


def main():
    for latency, interval in ((4, 2), (7, 3)):
        reports = {}
        outputs = {}
        for enable in (0, 1):
            reports[enable], outputs[enable] = run_configuration(enable, latency, interval)
            for workload in range(len(WORKLOADS)):
                for offset in range(4):
                    validate_case(workload, offset, reports[enable][(workload, offset)], enable)
            print(f"PASS: {len(reports[enable])} Stage 5 hart cases ENABLE={enable} LAT={latency} II={interval}")
        rows = compare_modes(reports[0], reports[1])
        weighted_disabled = sum(row["disabled_cycles"] for row in rows) / sum(row["retired"] for row in rows)
        weighted_enabled = sum(row["enabled_cycles"] for row in rows) / sum(row["retired"] for row in rows)
        print(
            f"PASS: enabled/disabled retirement, accepted-demand, register, and refill traces match "
            f"at {latency}/{interval}; weighted CPI {weighted_disabled:.4f} -> {weighted_enabled:.4f}"
        )
        if (latency, interval) == (4, 2):
            print("workload | offset | disabled cycles | enabled cycles | retired | net saved | younger wait | younger retired during refill")
            for row in rows:
                print(
                    f'{row["workload"]} | {row["offset"]} | {row["disabled_cycles"]} | '
                    f'{row["enabled_cycles"]} | {row["retired"]} | {row["net_cycles_saved"]} | '
                    f'{row["younger_wait_cycles"]} | {row["younger_retired_in_refill"]}'
                )
            print("TRACE SAMPLE: enabled back-to-back independent load, word offset 0")
            for line in outputs[1].splitlines():
                if line.startswith(("EARLY_PRE case=0 offset=0", "EARLY_POST case=0 offset=0",
                                    "WAIT_PRE case=0 offset=0", "WAIT_POST case=0 offset=0")):
                    print(line)


if __name__ == "__main__":
    main()
