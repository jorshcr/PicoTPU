# Retired testbenches

These are not run by `hardware/scripts/run_tb.sh`, which only runs `hardware/testbench/*_tb.sv`.

- `SystolicController_tb.sv` and `SystolicControllerPost_tb.sv` test `SystolicController`, which `Tile_Controller` replaced. They no longer build. `Tile_Controller_tb.sv` and `Tile_Controller_Diagonal_tb.sv` cover `Tile_Controller`.
