`timescale 1ns/1ps
// Nexys A7 system: 100 MHz inference, MIG ui_clk control, camera PCLK capture.
module PicoTPU_Top #(parameter int FRAME_SIZE=416) (
    input  logic CLK100MHZ,
    input  logic CPU_RESETN,
    input  logic btn_center,            // capture one frame
    input  logic UART_TXD_IN,     // from the PC (FTDI TXD)
    output logic UART_RXD_OUT,    // to the PC (FTDI RXD)
    output logic CA, CB, CC, CD, CE, CF, CG, DP,
    output logic [7:0] AN,

    // OV7670 (pin mapping in PicoTPU_Top.xdc)
    input  logic [7:0] cam_data,
    input  logic pclk,
    input  logic cam_href,
    input  logic cam_vsync,
    output logic cam_xclk,
    output logic cam_sioc,
    inout  wire cam_siod,
    output logic cam_reset,       // active low on the module

    //-------------------------------------------//

    // DDR2 pins, placed by the MIG IP constraints
    inout  wire [15:0] ddr2_dq,
    inout  wire [1:0] ddr2_dqs_n,
    inout  wire [1:0] ddr2_dqs_p,
    output wire [12:0] ddr2_addr,
    output wire [2:0] ddr2_ba,
    output wire ddr2_ras_n,
    output wire ddr2_cas_n,
    output wire ddr2_we_n,
    output wire [0:0] ddr2_ck_p,
    output wire [0:0] ddr2_ck_n,
    output wire [0:0] ddr2_cke,
    output wire [0:0] ddr2_cs_n,
    output wire [1:0] ddr2_dm,
    output wire [0:0] ddr2_odt
);
    localparam string TABLE_FILE = FRAME_SIZE == 416 ? "planar_network_416.mem" :
                                   FRAME_SIZE == 256 ? "planar_network_256.mem" : "";
    if (TABLE_FILE == "") initial $fatal(1, "Select a supported frame size");

    logic clk, rst, ui_clk, ui_rst, init_calib_complete, configured;
    logic model_ready, frame_armed, capture_active, infer_armed, export_active;
    logic model_commit, frame_commit, frame_abort, export_commit;
    logic upload_valid, upload_ready;
    logic [26:0] upload_byte_addr;
    logic [127:0] upload_data;
    logic [15:0] upload_mask;
    logic [3:0] state_code;
    logic [4:0] step_index;
    logic inference_owner, run_toggle, finished_toggle, run_seen, active;
    logic net_done, net_error;
    (* ASYNC_REG="TRUE" *) logic [1:0] run_sync;
    wire net_start = run_sync[1] != run_seen;
    typedef struct packed {
        logic en;
        logic [2:0] cmd;
        logic [26:0] addr;
        logic wren, last;
        logic [127:0] data;
        logic [15:0] mask;
    } mig_request_t;
    mig_request_t host, network;

    mig_request_t selected;
    logic core_ready, core_wdf_ready, core_rd_valid;
    logic [127:0] core_rd_data;
    assign selected = inference_owner ? network : host;

    // A fresh start clears the network's previous sticky done indication.
    always_ff @(posedge clk) begin
        if (rst) begin
            run_sync <= 0;
            run_seen <= 0;
            finished_toggle <= 0;
            active <= 0;
        end else begin
            run_sync <= {run_sync[0],run_toggle};
            if (net_start) begin
                run_seen <= run_sync[1];
                active <= 1;
            end else if (active && net_done) begin
                finished_toggle <= run_seen;
                active <= 0;
            end
        end
    end

    inference_top #(.TABLE_FILE(TABLE_FILE)) inference_engine (
        .step_done(), .error_step(),
        .app_rdy(core_ready && inference_owner), .app_wdf_rdy(core_wdf_ready && inference_owner),
        .app_rd_data_valid(core_rd_valid && inference_owner), .app_rd_data(core_rd_data),
        .app_en(network.en), .app_cmd(network.cmd), .app_addr(network.addr),
        .app_wdf_wren(network.wren), .app_wdf_end(network.last),
        .app_wdf_data(network.data), .app_wdf_mask(network.mask), .*
    );

    system_controller system_controller (
        .button(btn_center && configured), .failed(net_error),
        .upload_last(1'b0), .read_valid(1'b0), .read_last(1'b0), .result_ready(1'b0),
        .read_byte_addr(27'd0), .read_ready(), .result_valid(), .result_data(),
        .app_rdy(core_ready), .app_wdf_rdy(core_wdf_ready), .app_rd_data_valid(core_rd_valid),
        .app_rd_data(core_rd_data), .app_en(host.en), .app_cmd(host.cmd), .app_addr(host.addr),
        .app_wdf_wren(host.wren), .app_wdf_end(host.last), .app_wdf_data(host.data),
        .app_wdf_mask(host.mask), .*
    );

    peripherals #(.FRAME_SIZE(FRAME_SIZE)) peripherals (
        .core_en(selected.en), .core_cmd(selected.cmd), .core_addr(selected.addr),
        .core_wren(selected.wren), .core_end(selected.last), .core_data(selected.data),
        .core_mask(selected.mask), .*
    );
endmodule
