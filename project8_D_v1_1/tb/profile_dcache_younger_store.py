"""Compare directed hart store interlocking in both D-cache modes."""
import os
from pathlib import Path
import subprocess
import tempfile


TB = Path(__file__).resolve().parent
ROOT = TB.parent
TOP = "dcache_younger_store_hart_tb"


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
            text=True, timeout=60,
        )
    if result.returncode:
        raise RuntimeError(result.stdout[-5000:] + result.stderr[-1000:])

    marker = f"PASS: Stage 6 younger-store hart suite ENABLE={enable} LAT={latency} II={interval}"
    if marker not in result.stdout:
        raise RuntimeError(f"missing completion marker for {enable}/{latency}/{interval}")
    cases = {}
    for line in result.stdout.splitlines():
        fields = line.split()
        if not fields or fields[0] not in {
            "RET", "REQ", "ARCH", "READ", "WRITE", "RESULT",
        }:
            continue
        offset = int(fields[1])
        case = cases.setdefault(offset, {})
        if fields[0] == "ARCH":
            case["ARCH"] = fields[2:]
        elif fields[0] == "RESULT":
            case["RESULT"] = {
                name: int(value)
                for name, value in (field.split("=", 1) for field in fields[2:])
            }
        else:
            case.setdefault(fields[0], []).append(fields[2:])
    if len(cases) != 4:
        raise RuntimeError(f"expected four word-offset cases, found {len(cases)}")
    return cases, result.stdout


def validate_case(offset, case, enable):
    result = case["RESULT"]
    expected = {
        "retired": 6, "load_accepts": 1, "load_completes": 1,
        "store_accepts": 1, "store_completes": 1, "early": enable,
        "reads": 4, "responses": 4, "enqueues": 1, "writes": 1,
    }
    for key, value in expected.items():
        if result[key] != value:
            raise RuntimeError(
                f"offset {offset} {key}={result[key]}, expected {value}"
            )
    if result["cycles"] <= 0 or result["cycles"] < result["retired"]:
        raise RuntimeError(f"invalid execution cycle count at offset {offset}")
    if enable and offset < 3 and result["wait"] == 0:
        raise RuntimeError(f"offset {offset}: store did not wait for background refill")
    if offset == 3 and result["wait"] != 0:
        raise RuntimeError("word-3 store waited after the refill had completed")
    if len(case.get("RET", [])) != 6 or len(case.get("REQ", [])) != 2:
        raise RuntimeError(f"offset {offset}: retirement or accepted request count differs")
    if len(case.get("READ", [])) != 4 or len(case.get("WRITE", [])) != 1:
        raise RuntimeError(f"offset {offset}: backing transaction count differs")
    return result


def compare_modes(disabled, enabled):
    for offset in range(4):
        base, early = disabled[offset], enabled[offset]
        for key in ("RET", "REQ", "ARCH", "READ", "WRITE"):
            if base.get(key) != early.get(key):
                raise RuntimeError(f"{key} trace differs at word offset {offset}")
        base_metrics = validate_case(offset, base, 0)
        early_metrics = validate_case(offset, early, 1)
        if base_metrics["retired"] != early_metrics["retired"]:
            raise RuntimeError(f"retired count differs at word offset {offset}")
        print(
            f"word {offset}: cycles disabled/enabled="
            f"{base_metrics['cycles']}/{early_metrics['cycles']}, "
            f"wait={early_metrics['wait']}, "
            f"net saved={base_metrics['cycles']-early_metrics['cycles']}"
        )


def main():
    for latency, interval in ((4, 2), (7, 3)):
        reports = {}
        outputs = {}
        for enable in (0, 1):
            reports[enable], outputs[enable] = run_configuration(
                enable, latency, interval
            )
            for offset, case in reports[enable].items():
                validate_case(offset, case, enable)
            print(
                f"PASS: 4 word offsets ENABLE={enable} LAT={latency} II={interval}"
            )
        compare_modes(reports[0], reports[1])
        if (latency, interval) == (4, 2):
            print("TRACE: enabled word-offset-0 younger-store wait and handoff")
            for line in outputs[1].splitlines():
                if "offset=0" in line and line.startswith(("STORE_WAIT_", "STORE_ACCEPT_")):
                    print(line)
        print(
            f"PASS: Stage 6 architectural, request, refill, and backing-write "
            f"traces match at {latency}/{interval}"
        )


if __name__ == "__main__":
    main()
