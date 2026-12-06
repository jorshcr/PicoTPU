create_clock -name engine -period 10.000 [get_ports clk]
create_clock -name mig_ui -period 12.307692 [get_ports ui_clk]
set_clock_groups -asynchronous -group [get_clocks engine] -group [get_clocks mig_ui]
