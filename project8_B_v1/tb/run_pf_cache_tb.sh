#!/bin/bash
# Directed prefetch tests across memory timings and early-restart settings.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
RTL=$HERE/../rtl
W=${1:-/tmp/pf_cache_tb}
mkdir -p "$W"
bad=0
for er in 1 0; do
  for cfg in "4 2" "2 1" "6 3" "8 4" "3 1"; do
    set -- $cfg
    iverilog -g2012 -s pf_cache_tb -Ppf_cache_tb.LAT=$1 -Ppf_cache_tb.INT=$2 -Ppf_cache_tb.ER=$er \
      -o "$W/t.vvp" "$HERE/pf_cache_tb.v" "$RTL"/*.v || exit 1
    vvp "$W/t.vvp" > "$W/out_${er}_$1_$2.txt" 2>&1
    grep -E "FAIL|RESULT|TIMEOUT" "$W/out_${er}_$1_$2.txt"
    grep -q "PASS" "$W/out_${er}_$1_$2.txt" || bad=1
  done
done
[ $bad -eq 0 ] && echo "ALL PASS" || echo "SOME FAILED"
exit $bad
