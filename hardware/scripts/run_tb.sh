#!/usr/bin/env bash
# Build and run hardware testbenches with Verilator.
#
# Usage: hardware/scripts/run_tb.sh [Name ...]
#   Name is the testbench without the _tb.sv suffix (e.g. ConvEngineTop).
#   With no names, runs every hardware/testbench/*_tb.sv (legacy/ is skipped), then every
#   hardware/experimental/<group>/testbench/*_tb.sv.
#
# Simulations run from hardware/sim, because testbenches read fixtures via
# ../testbench/data/... and the plot scripts read their CSV outputs from there.
# Testbench support files (testbench/*.sv not ending in _tb.sv, e.g. MigUiModel.sv) are
# compiled with every testbench, as are hardware/board/mig_test/*.sv and
# hardware/board/system/*.sv except *_top.sv (those instantiate Vivado IP).
# An experimental group's testbench is compiled with the group's own .sv files, its
# sim_models/ (simulation-only stand-ins, e.g. for Vivado XPM macros) and hardware/rtl/*.sv
# except the files the group replaces with its own version of the same name. Experimental
# groups are not part of any Vivado build.
# A testbench passes when it builds, exits 0, and prints a line starting PASS.
# It is skipped (not failed) when it exits 0 and prints a line starting SKIP instead, e.g.
# InferenceCore_real without its generated data. A summary line ends the run.
set -u

hw_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
sim_dir="$hw_dir/sim"
mkdir -p "$sim_dir"

if [ "$#" -gt 0 ]; then
    names=("$@")
else
    names=()
    for f in "$hw_dir"/testbench/*_tb.sv "$hw_dir"/experimental/*/testbench/*_tb.sv; do
        [ -f "$f" ] || continue
        n="$(basename "$f" _tb.sv)"
        names+=("$n")
    done
fi

support=()
for f in "$hw_dir"/testbench/*.sv; do
    case "$f" in *_tb.sv) ;; *) support+=("$f") ;; esac
done
for f in "$hw_dir"/board/mig_test/*.sv "$hw_dir"/board/system/*.sv; do
    case "$f" in *_top.sv) ;; *) support+=("$f") ;; esac
done

failed=0
n_pass=0
n_skip=0
n_fail=0
for name in "${names[@]}"; do
    tb="$hw_dir/testbench/${name}_tb.sv"
    obj="$sim_dir/obj_${name}"
    log="$sim_dir/${name}.log"
    sources=("$hw_dir"/rtl/*.sv)
    if [ ! -f "$tb" ]; then
        tb="$(ls "$hw_dir"/experimental/*/testbench/"${name}_tb.sv" 2>/dev/null | head -1)"
        if [ -z "$tb" ]; then
            echo "FAIL $name: no such testbench"; failed=1; n_fail=$((n_fail + 1)); continue
        fi
        group="$(dirname "$(dirname "$tb")")"
        sources=()
        for f in "$hw_dir"/rtl/*.sv; do
            [ -f "$group/$(basename "$f")" ] || sources+=("$f")
        done
        sources+=("$group"/*.sv)
        [ -d "$group/sim_models" ] && sources+=("$group"/sim_models/*.sv)
    fi
    if ! verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style \
            --top-module "${name}_tb" -Mdir "$obj" \
            "${sources[@]}" "${support[@]}" "$tb" > "$log.build" 2>&1; then
        echo "FAIL $name: build failed (see $log.build)"
        grep -m5 '%Error' "$log.build"
        failed=1; n_fail=$((n_fail + 1)); continue
    fi
    (cd "$sim_dir" && "$obj/V${name}_tb") > "$log" 2>&1
    status=$?
    pass_line="$(grep '^PASS' "$log" | tail -1)"
    skip_line="$(grep '^SKIP' "$log" | tail -1)"
    if [ "$status" -eq 0 ] && [ -n "$pass_line" ]; then
        echo "OK   $name: $pass_line"
        n_pass=$((n_pass + 1))
    elif [ "$status" -eq 0 ] && [ -n "$skip_line" ]; then
        echo "SKIP $name: $skip_line"
        n_skip=$((n_skip + 1))
    else
        n_fail=$((n_fail + 1))
        echo "FAIL $name: exit $status (see $log)"
        grep -m5 -E '%Error|%Fatal|Fatal|FAIL' "$log"
        failed=1
    fi
done
echo "Summary: $n_pass passed, $n_skip skipped, $n_fail failed"
exit "$failed"
