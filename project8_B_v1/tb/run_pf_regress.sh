#!/bin/bash
# Baseline-vs-B_v1 regression: retire traces must be identical; CPI and
# instruction-memory read counts are reported for each case.
# usage: tb/run_pf_regress.sh <baseline_rtl_dir> [workdir]
#   <baseline_rtl_dir>: copy of the pre-B_v1 rtl/ directory (reference design)
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
RTL=$HERE/../rtl
BASE=$(cd "$1" && pwd)
W=${2:-/tmp/pf_regress}
mkdir -p "$W"
TOP=hart_cmp_tb

fail=0; n=0
printf "%-26s %8s %8s %7s %7s %s\n" "case" "baseCPI" "newCPI" "bReads" "nReads" "trace"
for cfg in "4 2" "2 1" "6 3" "8 4"; do
  set -- $cfg; L=$1; I=$2
  for v in base new; do
    if [ $v = base ]; then SRC="$BASE"; else SRC="$RTL"; fi
    iverilog -g2012 -s $TOP -P$TOP.LATENCY=$L -P$TOP.INTERVAL=$I -o "$W/$v.vvp" \
      "$HERE/hart_cmp_tb.v" "$SRC"/*.v || exit 1
  done
  for kind in mix loops far calls branchy; do
    for seed in 1 2 3 4 5 6; do
      P="$W/p_${kind}_$seed.mem"
      python3 "$HERE/pf_gen.py" "$P" $seed $kind 700
      for v in base new; do vvp "$W/$v.vvp" +prog="$P" > "$W/$v.out" 2>&1; done
      n=$((n+1))
      if diff <(grep '^T ' "$W/base.out") <(grep '^T ' "$W/new.out") >/dev/null \
         && grep -q "^RESULT" "$W/new.out" && ! grep -q "TIMEOUT" "$W/new.out"; then st=same
      else st=DIFF; fail=$((fail+1)); fi
      b=$(grep '^RESULT' "$W/base.out" | sed 's/.*imem_reads=\([0-9]*\) CPI=\(.*\)/\2 \1/')
      nw=$(grep '^RESULT' "$W/new.out" | sed 's/.*imem_reads=\([0-9]*\) CPI=\(.*\)/\2 \1/')
      printf "%-26s %8s %8s %7s %7s %s\n" "${kind}_$seed L${L}I${I}" ${b% *} ${nw% *} ${b#* } ${nw#* } $st
    done
  done
done
echo "cases=$n mismatches=$fail"
[ $fail -eq 0 ]
