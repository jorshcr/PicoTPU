# req_meta -> req_sync -> descriptor capture spans at least two UI periods
# after launch. Budget one 81.25 MHz UI period (rounded down) for payload routing.
set_max_delay -datapath_only 12.300 -from [get_cells -hier -filter {IS_SEQUENTIAL && NAME =~ */transfer_controller/read_desc_src_reg*}] -to [get_cells -hier -filter {IS_SEQUENTIAL && NAME =~ */transfer_controller/read_desc_ui_reg*}]
