`timescale 1ns / 1ps

// MemPort64ToMig: adapts the 8-byte-word memory port used by every DDR client to the
// 7-series MIG user interface (128-bit app data, one MIG command per 8-byte access).
// Inputs: 64-bit read/write requests (valid/ready). Outputs: in-order 64-bit read responses.
// Writes push the data beat first, then the command; the byte mask selects the 64-bit half.
// Reads record addr[0] in a 32-deep tag FIFO to pick the half of each returned 128-bit word.
// Timing: 3 clocks per write and 2 clocks per read issue with no MIG stalls; read latency is
// the MIG latency plus 1 clock for the registered response.
// Check app_addr width (27 here) against the generated MIG; the MIG ORDERING option should
// be STRICT so reads and writes complete in issue order.

module MemPort64ToMig (
    input  logic clk, rst,

    // Memory port from DDR clients, in 8-byte words
    input  logic m_req_valid,
    input  logic m_req_we,
    input  logic [23:0] m_req_addr,
    input  logic [63:0] m_req_wdata,
    output logic m_req_ready,
    output logic m_rsp_valid,
    output logic [63:0] m_rsp_rdata,
    output logic idle, // no command pending and no read outstanding

    //-------------------------------------------//

    // MIG user interface
    output logic [26:0] app_addr,
    output logic [2:0] app_cmd,
    output logic app_en,
    input  logic app_rdy,
    output logic [127:0] app_wdf_data,
    output logic app_wdf_end,
    output logic app_wdf_wren,
    output logic [15:0] app_wdf_mask,
    input  logic app_wdf_rdy,
    input  logic [127:0] app_rd_data,
    input  logic app_rd_data_valid,
    input  logic app_rd_data_end
);
    typedef enum logic [1:0] {
        IDLE, WRITE_DATA, WRITE_CMD, READ_CMD
    } state_t;
    state_t state;

    localparam logic [2:0] CMD_WRITE = 3'b000;
    localparam logic [2:0] CMD_READ = 3'b001;

    logic [23:0] addr_latched;
    logic [63:0] wdata_latched;

    // Read tag FIFO: which 64-bit half of each returned MIG word belongs to the requester
    logic tag_mem [0:31];
    logic [4:0] tag_wr_ptr, tag_rd_ptr;
    logic [5:0] tag_count;
    wire tag_push = m_req_valid && m_req_ready && !m_req_we;
    wire tag_pop = app_rd_data_valid;

    // Output Function Logic Based on States
    assign m_req_ready = !rst && (state == IDLE) && (tag_count < 6'd32);
    assign idle = (state == IDLE) && (tag_count == 0);
    assign app_addr = {1'b0, addr_latched[23:1], 3'b000};
    assign app_cmd = (state == READ_CMD) ? CMD_READ : CMD_WRITE;
    assign app_en = (state == WRITE_CMD) || (state == READ_CMD);
    assign app_wdf_wren = (state == WRITE_DATA);
    assign app_wdf_end = (state == WRITE_DATA);
    assign app_wdf_data = {wdata_latched, wdata_latched};
    // Mask bit 1 means the byte is not written
    assign app_wdf_mask = addr_latched[0] ? 16'h00FF : 16'hFF00;

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            addr_latched <= 0;
            wdata_latched <= 0;
        end else begin
            case (state)
                IDLE: begin
                    // data path
                    if (m_req_valid && m_req_ready) begin
                        addr_latched <= m_req_addr;
                        wdata_latched <= m_req_wdata;
                    end

                    // state transitions
                    if (m_req_valid && m_req_ready) begin
                        if (m_req_we) state <= WRITE_DATA;
                        else state <= READ_CMD;
                    end
                end
                WRITE_DATA: begin
                    // state transitions, data beat goes before its command
                    if (app_wdf_rdy) state <= WRITE_CMD;
                end
                WRITE_CMD: begin
                    // state transitions
                    if (app_rdy) state <= IDLE;
                end
                READ_CMD: begin
                    // state transitions
                    if (app_rdy) state <= IDLE;
                end
            endcase
        end
    end

    // Tag FIFO and registered read response, in MIG return order
    always_ff @(posedge clk) begin
        if (rst) begin
            tag_wr_ptr <= 0;
            tag_rd_ptr <= 0;
            tag_count <= 0;
            m_rsp_valid <= 0;
            m_rsp_rdata <= 0;
        end else begin
            if (tag_push) begin
                tag_mem[tag_wr_ptr] <= m_req_addr[0];
                tag_wr_ptr <= tag_wr_ptr + 1'b1;
            end
            m_rsp_valid <= tag_pop;
            if (tag_pop) begin
                if (tag_mem[tag_rd_ptr]) m_rsp_rdata <= app_rd_data[127:64];
                else m_rsp_rdata <= app_rd_data[63:0];
                tag_rd_ptr <= tag_rd_ptr + 1'b1;
            end
            tag_count <= tag_count + {5'b0, tag_push} - {5'b0, tag_pop};
        end
    end

    // app_rd_data_end is always high with a single 128-bit beat per command (4:1 DDR2 x16)
    wire unused_rd_end = app_rd_data_end;

endmodule
