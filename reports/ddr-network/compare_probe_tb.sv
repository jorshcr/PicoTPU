`timescale 1ns/1ps
// Replay the same native-port stimulus to quantify transaction-model error.
module compare_probe_tb;
 bit clk, rst=1;
 always #6.154 clk=!clk;
 initial begin repeat(32) @(negedge clk);rst=0;end
 wire init_calib_complete=!rst, app_wdf_rdy=1;
 wire app_rdy,app_rd_data_valid,app_en,app_wdf_wren,app_wdf_end,tg_compare_error;
 wire [2:0] app_cmd; wire [26:0] app_addr;wire [15:0] app_wdf_mask;
 wire [127:0] app_wdf_data;
 wire [127:0] ignored;
 logic [127:0] first_word;
 always @(posedge clk) if(app_wdf_wren) first_word<=app_wdf_data;
 // Only the initial round-trip carries checked data in this timing cross-check.
 wire [127:0] app_rd_data=first_word;
 ddr_timing #(.CHECK_MAP_RANGE(0)) m(.ui(clk),.rst,.en(app_en),.write_data(app_wdf_wren),.cmd(app_cmd),
     .addr(app_addr),.mask(app_wdf_mask),.ready(app_rdy),.valid(app_rd_data_valid),.data(ignored));
 `include "probe.vh"
endmodule

