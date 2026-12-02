#!/usr/bin/env bash
# Build and run hardware testbenches with Verilator.
#
# Usage: hardware/scripts/run_tb.sh [Name ...]
#   Name is the testbench without the _tb.sv suffix (e.g. ConvEngineTop).
#   With no names, runs every hardware/testbench/*_tb.sv (legacy/ is skipped).
#
# Simulations run from hardware/sim, because testbenches read fixtures via
# ../testbench/data/... and the plot scripts read their CSV outputs from there.
# Testbench support files (testbench/*.sv not ending in _tb.sv, e.g. MigUiModel.sv) are
# compiled with every testbench.
# A testbench passes when it builds, exits 0, and prints a line starting PASS.
set -u

hw_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
sim_dir="$hw_dir/sim"
mkdir -p "$sim_dir"

if [ "$#" -gt 0 ]; then
    names=("$@")
else
    names=()
    for f in "$hw_dir"/testbench/*_tb.sv; do
        n="$(basename "$f" _tb.sv)"
        names+=("$n")
    done
fi

support=()
for f in "$hw_dir"/testbench/*.sv; do
    case "$f" in *_tb.sv) ;; *) support+=("$f") ;; esac
done

failed=0
for name in "${names[@]}"; do
    tb="$hw_dir/testbench/${name}_tb.sv"
    obj="$sim_dir/obj_${name}"
    log="$sim_dir/${name}.log"
    if [ ! -f "$tb" ]; then
        echo "FAIL $name: no such testbench $tb"; failed=1; continue
    fi
    if ! verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style \
            --top-module "${name}_tb" -Mdir "$obj" \
            "$hw_dir"/rtl/*.sv "${support[@]}" "$tb" > "$log.build" 2>&1; then
        echo "FAIL $name: build failed (see $log.build)"
        grep -m5 '%Error' "$log.build"
        failed=1; continue
    fi
    (cd "$sim_dir" && "$obj/V${name}_tb") > "$log" 2>&1
    status=$?
    pass_line="$(grep '^PASS' "$log" | tail -1)"
    if [ "$status" -eq 0 ] && [ -n "$pass_line" ]; then
        echo "OK   $name: $pass_line"
    else
        echo "FAIL $name: exit $status (see $log)"
        grep -m5 -E '%Error|%Fatal|Fatal|FAIL' "$log"
        failed=1
    fi
done
exit "$failed"
