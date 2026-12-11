# A_v1: sequential instruction prefetch

Only the hart's read-only instruction-cache instance enables prefetching.
The starting RTL has one IF/ID, ID/EX, EX/MEM and MEM/WB path, single
instruction retirement, RV32I decode, separate instruction/data buses and
a dynamic predictor (16 two-bit counters and a tagged target table).
The instruction cache has 32 sets, two ways and four 32-bit words per
line: 1024 bytes total. The local hart bench sets both memories to latency
4, initiation interval 2. Neither value is hardcoded in the cache.

## What is being measured

- On a word-zero fetch, the only candidate is `(PC >> 4) + 1` in
  28-bit line-address arithmetic. Both ways of the target set and the
  one-line buffer are checked. Nonzero offsets never trigger a prefetch.
- One 128-bit buffer holds either a partial or a complete line, not both.
  Speculation never writes a cache tag, data word or MRU bit. On demand,
  a complete buffer hit returns the addressed word and installs the line
  using the same empty-way-first, otherwise non-MRU choice as a refill.
  A demand for an incomplete target joins it rather than rereading it.
  A word-zero demand that joins triggers its successor on promotion.
- Demand reads take the issue slots first. Once all four are accepted,
  prefetch can use spare slots while demand replies are still returning.
  An unrelated demand miss stops further old-target issues immediately.
  A new eligible word-zero hit can also replace a stale speculative stream.
  Accepted canceled reads are counted, including a reply on the cancel
  edge. Their ordered responses are discarded, not written to a newer
  demand line; demand issue need not wait for them to drain.
- Cache hits do not wait for prefetch. The hart's pending-PC, redirect,
  discard, stall, flush and retirement logic is unchanged. The only clock
  is `i_clk`. No branch-directed target, three-line search, data-cache
  change, ISA change or replacement-policy change is included.

**Limits and trade-offs.** The interface guarantees ordered replies and
the local memory clears pending transactions on synchronous reset. Already
accepted wrong-path traffic can cost bandwidth. The design waits for the
whole joined line rather than forwarding individual words. It can hide
sequential fetch latency but may not help jump-heavy code. The buffer
adds 16 bytes of data plus a line address, flags and counters. The next-set
tag lookup, prefetch-hit return mux and full-line promotion write path
can cost area and Fmax. No formal course rule sheet, numerical allowance
for metadata, official submission manifest or synthesis flow was found
within this project; official compliance, timing and area remain unverified.
There are no intentional policy deviations.

## Evidence and reproduction

| Workload or source | Starting design | A_v1 |
|---|---:|---:|
| User-supplied course CPI | 1.5001 | Not measured |
| User-supplied course area | 0.8797 mm² | Not measured |
| Fmax | Unavailable | Not measured |
| Course functional suite | 26/26 (user-supplied) | Not run |
| Local `tb/program.mem`, 121 instructions | 497 cycles, CPI 4.107438 | 373 cycles, CPI 3.082645 |

The local starting measurement was taken **before editing this project**,
not by running or modifying the sibling baseline directory. Every printed
retirement record matched, not just the count. A separate local store/load
loop with a taken back edge and a forward jump also produced identical
retirement records. Neither local program is the course CPI benchmark.

From `project8_A`, in Bash with Icarus Verilog (tested with 12.0), run:

```bash
set -e
work=$(mktemp -d ./.av1-run.XXXXXX)
cp tb/program.mem "$work/"
common=(rtl/{alu,branch,branch_predictor,cache,control,data_extender,dcache,forward,hazard,imm,memory_access,prefetcher,rf,trap,victim_cache}.v)
# Isolate the experiment switch without editing either project.
sed 's/\.INSTRUCTION_PREFETCH(1)/.INSTRUCTION_PREFETCH(0)/' rtl/hart.v > "$work/hart_off.v"
for mode in off on; do
    hart=rtl/hart.v
    if [ "$mode" = off ]; then hart="$work/hart_off.v"; fi
    iverilog -g2012 -s hart_tb -P hart_tb.DEBUG=0 -o "$work/$mode" \
        "${common[@]}" "$hart" rtl/tb_memory.v tb/tb.v
    (cd "$work" && vvp "$mode" > "$mode.log")
    grep -E 'Program halted|instructions retired|CPI:' "$work/$mode.log"
    grep '^\[' "$work/$mode.log" > "$work/$mode.trace"
done
diff -u "$work/off.trace" "$work/on.trace"
for latency in 2 4 6 11; do
    iverilog -g2012 -s prefetch_tb -P prefetch_tb.LATENCY="$latency" \
        -o "$work/check" rtl/{cache,prefetcher,tb_memory}.v tb/prefetch_tb.sv
    vvp "$work/check"
done
```

The directed bench checks returned words and accepted bus addresses,
cancellation at each of the five issue boundaries, hits during prefetch,
in-flight/complete hits, set-index wrap, duplicate suppression, reset
and demand-only eviction. The scratch directory contains the logs and
compiled simulations. For an official comparison, submit both designs
separately with identical workloads and synthesis constraints.

## Submission

Use the current RTL, **not** the inherited `rtl/p6.zip` or absolute paths
in the old simulator project. The design-only source manifest (top `hart`)
is `rtl/hart.v` plus all fifteen files in `common` above. Those sixteen
sources elaborate without either testbench or the memory model. No change
to the hart ports or required external grader wiring. Include any separate
course-required administrative files according to the actual assignment.
