`timescale 1ns/1ps
// Nexys A7 system: 100 MHz inference, MIG ui_clk control, camera PCLK capture.
module peripherals #(parameter int FRAME_SIZE=416) (
    input  logic CLK100MHZ,
    input  logic CPU_RESETN,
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
    output wire [0:0] ddr2_odt,

    output wire clk, rst, ui_clk, ui_rst, init_calib_complete, configured,
    input logic model_ready, frame_armed, capture_active, infer_armed, export_active,
    input logic [3:0] state_code,
    input logic [4:0] step_index,
    output wire model_commit, frame_abort, frame_commit, export_commit,
    output logic upload_valid,
    input logic upload_ready,
    output logic [26:0] upload_byte_addr,
    output logic [127:0] upload_data,
    output logic [15:0] upload_mask,

    // Shared application port for capture writes and inference
    input logic core_en, core_wren, core_end,
    input logic [2:0] core_cmd,
    input logic [26:0] core_addr,
    input logic [127:0] core_data,
    input logic [15:0] core_mask,
    output wire core_ready, core_wdf_ready, core_rd_valid,
    output wire [127:0] core_rd_data
);
    logic clk_mig_sys, clk_mig_ref, clk_xclk, clk_locked;
    logic ui_clk_sync_rst;
    logic [6:0] seg;
    logic siod_out, siod_oe;

    // MIG user interface
    logic [26:0] app_addr;
    logic [2:0] app_cmd;
    logic app_en, app_rdy, app_wdf_end, app_wdf_wren, app_wdf_rdy;
    logic app_rd_data_valid, app_rd_data_end;
    logic [127:0] app_wdf_data, app_rd_data;
    logic [15:0] app_wdf_mask;

    assign {CG, CF, CE, CD, CC, CB, CA} = seg;
    assign cam_siod = siod_oe ? siod_out : 1'bz;
    assign cam_reset = 1'b1;

    clk_wiz_cam clocks (
        .clk_in1(CLK100MHZ),
        .reset(!CPU_RESETN),
        .clk_out1(clk_mig_sys),
        .clk_out2(clk_mig_ref),
        .clk_out3(clk_xclk),
        .locked(clk_locked)
    );

    // Forward the 24 MHz XCLK to the camera pin
    ODDR #(.DDR_CLK_EDGE("OPPOSITE_EDGE"), .INIT(1'b0), .SRTYPE("SYNC")) xclk_forward (
        .Q(cam_xclk), .C(clk_xclk), .CE(1'b1), .D1(1'b1), .D2(1'b0), .R(1'b0), .S(1'b0)
    );

    mig_ddr2 mig (
        .ddr2_dq(ddr2_dq), .ddr2_dqs_n(ddr2_dqs_n), .ddr2_dqs_p(ddr2_dqs_p),
        .ddr2_addr(ddr2_addr), .ddr2_ba(ddr2_ba), .ddr2_ras_n(ddr2_ras_n),
        .ddr2_cas_n(ddr2_cas_n), .ddr2_we_n(ddr2_we_n), .ddr2_ck_p(ddr2_ck_p),
        .ddr2_ck_n(ddr2_ck_n), .ddr2_cke(ddr2_cke), .ddr2_cs_n(ddr2_cs_n),
        .ddr2_dm(ddr2_dm), .ddr2_odt(ddr2_odt),
        .app_sr_req(1'b0), .app_ref_req(1'b0), .app_zq_req(1'b0),
        .app_sr_active(), .app_ref_ack(), .app_zq_ack(),
        .sys_clk_i(clk_mig_sys),
        .clk_ref_i(clk_mig_ref),
        .sys_rst(CPU_RESETN && clk_locked),   // active low per the .prj
        .app_addr(app_addr), .app_cmd(app_cmd), .app_en(app_en), .app_rdy(app_rdy),
        .app_wdf_data(app_wdf_data), .app_wdf_end(app_wdf_end), .app_wdf_mask(app_wdf_mask),
        .app_wdf_wren(app_wdf_wren), .app_wdf_rdy(app_wdf_rdy),
        .app_rd_data(app_rd_data), .app_rd_data_end(app_rd_data_end),
        .app_rd_data_valid(app_rd_data_valid),
        .ui_clk(ui_clk), .ui_clk_sync_rst(ui_clk_sync_rst),
        .init_calib_complete(init_calib_complete)
    );

    // Run board peripherals on the MIG clock; release the engine reset on its clock.
    assign ui_rst = ui_clk_sync_rst;
    assign clk = clk_mig_sys;
    wire engine_reset_sync;
    xpm_cdc_async_rst #(.DEST_SYNC_FF(2), .RST_ACTIVE_HIGH(1)) reset_crossing (
        .src_arst(ui_rst), .dest_clk(clk), .dest_arst(engine_reset_sync)
    );
    // Assert immediately; release all distribution copies on the next engine edge.
    (* MAX_FANOUT = 128 *) logic engine_reset_dist;
    always_ff @(posedge clk or posedge engine_reset_sync)
        if (engine_reset_sync) engine_reset_dist <= 1'b1;
        else engine_reset_dist <= 1'b0;
    assign rst = engine_reset_dist;

    logic frame_word_valid, frame_word_ready, writer_idle;
    logic [23:0] frame_word_addr;
    logic [63:0] frame_word_data;
    logic camera_done, camera_error, capture_active_q;
    wire model_request = !ui_rst && init_calib_complete && !model_ready;
    always_ff @(posedge ui_clk) begin
        if (ui_rst) capture_active_q <= 0;
        else capture_active_q <= capture_active;
    end

    Ov7670Capture #(.FRAME_SIZE(FRAME_SIZE)) camera (
        .clk(ui_clk), .rst(ui_rst), .capture_start(capture_active && !capture_active_q),
        .frame_base(24'd0), .busy(), .frame_done(camera_done), .capture_error(camera_error),
        .words_written(), .m_req_valid(frame_word_valid), .m_req_we(),
        .m_req_addr(frame_word_addr), .m_req_wdata(frame_word_data),
        .m_req_ready(frame_word_ready), .*
    );

    Ov7670Sccb config_camera (.clk(ui_clk), .rst(ui_rst || !init_calib_complete),
        .done(configured), .entries_sent(), .sioc(cam_sioc), .siod_out(siod_out), .siod_oe(siod_oe));
    CameraFrameWriter #(.FRAME_SIZE(FRAME_SIZE)) frame_writer (.clk(ui_clk), .rst(ui_rst),
        .idle(writer_idle), .*);

    // Ignore a prior capture's sticky done until this capture has started.
    logic capture_started;
    always_ff @(posedge ui_clk) begin
        if (ui_rst || !capture_active) capture_started <= 0;
        else if (!camera_done) capture_started <= 1;
    end
    wire capture_finished = capture_started && camera_done && writer_idle;
    assign frame_abort = capture_finished && camera_error;
    assign frame_commit = capture_finished && !camera_error;

    // PC START closes the model upload or export session after accepted DDR commands drain.
    logic start_pulse, finish_pending, adapter_idle;
    wire uart_owner = model_request || export_active;
    always_ff @(posedge ui_clk) begin
        if (ui_rst || !uart_owner || (finish_pending && adapter_idle)) finish_pending <= 0;
        else if (start_pulse) finish_pending <= 1;
    end
    assign model_commit = finish_pending && adapter_idle && model_request;
    assign export_commit = finish_pending && adapter_idle && export_active;
    logic m_req_valid, m_req_ready, m_req_we, m_rsp_valid, adapter_ready;
    logic [23:0] m_req_addr;
    logic [63:0] m_req_wdata, m_rsp_rdata;
    logic [15:0] frames_received;
    wire [7:0] status_in = {FRAME_SIZE==416, model_request, model_ready, configured,
                             frame_armed, infer_armed, export_active, camera_error};
    UartDdrBridge uart (.clk(ui_clk), .rst(ui_rst), .uart_rx_pin(UART_TXD_IN),
        .uart_tx_pin(UART_RXD_OUT), .rx_byte(), .tx_active(), .last_nak(), .frame_lost(), .*);
    logic uart_en, uart_wren, uart_end;
    logic [2:0] uart_cmd;
    logic [26:0] uart_addr;
    logic [127:0] uart_data;
    logic [15:0] uart_mask;
    assign m_req_ready = uart_owner && adapter_ready;
    MemPort64ToMig pc_port (.clk(ui_clk), .rst(ui_rst), .idle(adapter_idle),
        .m_req_valid(m_req_valid && uart_owner), .m_req_ready(adapter_ready),
        .app_rdy(app_rdy && uart_owner), .app_wdf_rdy(app_wdf_rdy && uart_owner),
        .app_rd_data_valid(app_rd_data_valid && uart_owner), .app_en(uart_en),
        .app_cmd(uart_cmd), .app_addr(uart_addr), .app_wdf_wren(uart_wren),
        .app_wdf_end(uart_end), .app_wdf_data(uart_data), .app_wdf_mask(uart_mask), .*);
    assign core_ready = app_rdy && !uart_owner;
    assign core_wdf_ready = app_wdf_rdy && !uart_owner;
    assign core_rd_valid = app_rd_data_valid && !uart_owner;
    assign core_rd_data = app_rd_data;
    assign {app_en,app_cmd,app_addr,app_wdf_wren,app_wdf_end,app_wdf_data,app_wdf_mask} =
        uart_owner ? {uart_en,uart_cmd,uart_addr,uart_wren,uart_end,uart_data,uart_mask} :
                     {core_en,core_cmd,core_addr,core_wren,core_end,core_data,core_mask};

    // Left digit: system state. Right two: one-based network step (decimal).
    logic [4:0] step_gray, display_step;
    (* ASYNC_REG="TRUE" *) logic [4:0] step_meta, step_sync;
    always_ff @(posedge clk) step_gray <= step_index ^ (step_index >> 1);
    always_ff @(posedge ui_clk) begin
        step_meta <= step_gray;
        step_sync <= step_meta;
    end
    always_comb begin
        display_step[4]=step_sync[4];
        for(int i=3;i>=0;i--) display_step[i]=display_step[i+1]^step_sync[i];
    end
    wire [4:0] layer_number = display_step + 1'b1;
    wire [7:0] digits = layer_number >= 10 ? {4'd1,4'(layer_number-10)} : {4'd0,layer_number[3:0]};
    SevenSegHex display (.clk(ui_clk), .rst(ui_rst), .value({state_code,4'd0,
        frames_received, (state_code>=7 ? digits : 8'd0)}), .an(AN), .dp(DP), .seg(seg));
endmodule
