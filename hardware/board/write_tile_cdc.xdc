# B keeps the engine result bank and descriptor stable through write acknowledgment.
# The request crosses two UI flops before WRITE_TILE enables the writer snapshot.
# Limit only engine-launched paths to the data pins of that snapshot.
set_max_delay -datapath_only 12.300 -from [get_clocks clk_out1_clk_wiz_cam] -to [get_pins -of_objects [get_cells -hier -filter {IS_SEQUENTIAL && (NAME =~ */ddr_writer/write_tile_ui_reg* || NAME =~ */ddr_writer/write_desc_ui_reg*)}] -filter {REF_PIN_NAME == D}]
