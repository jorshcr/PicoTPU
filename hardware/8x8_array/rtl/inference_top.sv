`timescale 1ns/1ps
// Network sequencer in engine clk; pooling owns the native MIG port in ui_clk.
// Assert both resets together. The descriptor stays stable until the operation completes.
module inference_top #(
    parameter string TABLE_FILE = "planar_network_256.mem",
    parameter int NUM_STEPS = 15
)(
    input logic clk, rst, ui_clk, ui_rst, init_calib_complete, net_start,
    output logic net_done, net_error, step_done,
    output logic [4:0] error_step, step_index,
    input logic app_rdy, app_wdf_rdy, app_rd_data_valid,
    input logic [127:0] app_rd_data,
    output logic app_en, app_wdf_wren, app_wdf_end,
    output logic [2:0] app_cmd,
    output logic [26:0] app_addr,
    output logic [127:0] app_wdf_data,
    output logic [15:0] app_wdf_mask
);
    logic [8:0] x_in,y_in;
    logic [10:0] d_in,d_out;
    logic k3,act;
    logic [3:0] shift;
    logic [1:0] pool_stride;
    logic [23:0] in_base,out_base,w_base,b_base;
    logic conv_start,conv_ack,conv_done,conv_error,pool_start,pool_ack,pool_done,pool_error;
    Network_Controller #(.TABLE_FILE(TABLE_FILE),.NUM_STEPS(NUM_STEPS)) network_controller
        (.mem_idle(1'b1), .*); // Both completions below include native command acceptance.

    logic ce,cw,cend,pe,pw,pend;
    logic [2:0] cc,pc;
    logic [26:0] ca,pa;
    logic [127:0] cd,pd;
    logic [15:0] cm,pm;
    logic pool_owner;
    Convolution_Layer_Top convolution_layer (.layer_start(conv_start), .layer_ack(conv_ack), .layer_done(conv_done),
        .config_error(conv_error), .first_layer(1'b0), .kernel_3x3(k3), .activation_en(act),
        .width(x_in), .height(y_in), .input_map_base({in_base,3'b0}), .output_map_base({out_base,3'b0}),
        .weight_base({w_base,3'b0}), .bias_base({b_base,3'b0}), .shift_data(shift), .overwrite_safe(1'b1),
        .app_en(ce), .app_cmd(cc), .app_addr(ca), .app_wdf_wren(cw), .app_wdf_end(cend),
        .app_wdf_data(cd), .app_wdf_mask(cm), .app_rdy(app_rdy && !pool_owner),
        .app_wdf_rdy(app_wdf_rdy && !pool_owner), .app_rd_data_valid(app_rd_data_valid && !pool_owner), .*);

    // Toggle handshake: each new request carries one stable bundled descriptor.
    logic request_toggle, served_toggle;
    (* ASYNC_REG="TRUE" *) logic [1:0] req_sync, done_sync, err_sync;
    logic local_done,local_error,adapter_idle,returned_error;
    wire launch = req_sync[1] != served_toggle && !pool_owner && init_calib_complete;
    wire retire = pool_owner && local_done && adapter_idle;
    always_ff @(posedge ui_clk) begin
        if (ui_rst) begin
            req_sync<=0; pool_owner<=0; served_toggle<=0; returned_error<=0;
        end else begin
            req_sync <= {req_sync[0],request_toggle};
            if (launch) pool_owner<=1;
            if (retire) begin
                pool_owner<=0; served_toggle<=req_sync[1]; returned_error<=local_error;
            end
        end
    end
    always_ff @(posedge clk) begin
        if (rst) begin request_toggle<=0; done_sync<=0; err_sync<=0; end
        else begin
            if (pool_start) request_toggle<=!request_toggle;
            done_sync<={done_sync[0],served_toggle};
            err_sync<={err_sync[0],returned_error};
        end
    end
    assign pool_done = done_sync[1]==request_toggle;
    assign pool_error = err_sync[1];
    logic m_req_valid,m_req_we,m_req_ready,m_rsp_valid;
    logic [23:0] m_req_addr;
    logic [63:0] m_req_wdata,m_rsp_rdata;
    PoolEngine pool (.clk(ui_clk), .rst(ui_rst), .layer_start(launch), .layer_ack(retire),
        .layer_done(local_done), .layer_error(local_error), .*);
    MemPort64ToMig pool_port (.clk(ui_clk), .rst(ui_rst), .idle(adapter_idle),
        .app_en(pe), .app_addr(pa), .app_cmd(pc), .app_wdf_wren(pw), .app_wdf_end(pend),
        .app_wdf_data(pd), .app_wdf_mask(pm), .app_rdy(app_rdy && pool_owner),
        .app_wdf_rdy(app_wdf_rdy && pool_owner), .app_rd_data_valid(app_rd_data_valid && pool_owner),
        .app_rd_data_end(app_rd_data_valid && pool_owner), .*);
    assign {app_en,app_cmd,app_addr,app_wdf_wren,app_wdf_end,app_wdf_data,app_wdf_mask} =
        pool_owner ? {pe,pc,pa,pw,pend,pd,pm} : {ce,cc,ca,cw,cend,cd,cm};
endmodule
