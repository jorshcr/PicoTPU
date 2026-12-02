# Only the D pins of first-stage synchronizers accept asynchronous control levels.
# Bound their routing to one destination period. Second-stage paths retain setup/hold.
set to_engine [get_pins -hier -regexp {(.*/)?(window_row_loader/done_meta_reg|layer_controller/done_meta_reg\[[0-2]\]|run_sync_reg\[0\]|inference_engine/(done_sync|err_sync)_reg\[0\])/D}]
set_max_delay -datapath_only 10.000 -from [get_clocks clk_pll_i] -to $to_engine
set to_ui [get_pins -hier -regexp {(.*/)?(transfer_controller/req_meta_reg\[[0-2]\]|inference_engine/req_sync_reg\[0\]|system_controller/(finish_sync|fail_sync)_reg\[0\]|peripherals/step_meta_reg\[[0-4]\]|ddr_reader/commit_meta_reg)/D}]
set_max_delay -datapath_only 12.300 -from [get_clocks clk_out1_clk_wiz_cam] -to $to_ui
# Pool descriptors stay stable through completion. The synchronized request enables capture.
# Scope by the held network descriptor source as well as the pool destination.
# Synthesis can pack its capture registers into DSP B and C input registers.
set pool_descriptor_src [get_cells -hier -filter {IS_SEQUENTIAL && NAME =~ */network_controller/row_latched_reg*}]
set pool_capture [get_pins -hier -regexp {.*/pool/((x_in|y_in|d_in|pool_stride|in_base|out_base)_latched_reg\[[0-9]+\]/D|block_pos2/B\[[0-9]+\]|out_ptr0/C\[[0-9]+\])}]
set_max_delay -datapath_only 12.300 -from $pool_descriptor_src -to $pool_capture
