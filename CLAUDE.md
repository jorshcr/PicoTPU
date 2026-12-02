# Project rules
- Target: Tiny YOLOv2 INT8 on Digilent Nexys A7-100T (xc7a100tcsg324-1), DDR2 via MIG.
- Simulator: Verilator 5.x. Every RTL change needs a self-checking testbench that prints PASS or exits with $fatal.
- Run testbenches with hardware/scripts/run_tb.sh (runs from hardware/sim). Keep that convention.
- software/golden/int_ref.py (once it exists) is the source of truth for all numeric results. Hardware must match it exactly.
- After any RTL change, rerun every testbench and paste the PASS lines.
- Never claim something works without showing the test output.
- Testbench outputs (csv, logs, build dirs) are never committed.
- Docs and comments: plain technical language, no em dashes.
- When a task is done: git add, commit with a descriptive message, git push origin dev.
