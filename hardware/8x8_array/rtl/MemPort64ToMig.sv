`timescale 1ns / 1ps

// MemPort64ToMig: adapts the 8-byte-word memory port used by every DDR client to the
// 7-series MIG user interface (128-bit app data, one MIG command per 8-byte access).
// Inputs: 64-bit read/write requests (valid/ready). Outputs: in-order 64-bit read responses.
// Accepted requests enter a command FIFO in request order, so reads and writes reach the MIG
// in the order they were accepted. A write's data beat goes into the MIG write FIFO as its own
// stream, ahead of its command; a write command waits until its beat has been taken.
// The byte mask selects the 64-bit half; reads record addr[0] in a 32-deep tag FIFO to pick
// the half of each returned 128-bit word.
// Timing: one request per clock when the MIG is ready; a request reaches app_en 1 clock after
// it is accepted; read latency is the MIG latency plus 1 clock for the registered response.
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
    localparam logic [2:0] CMD_WRITE = 3'b000;
    localparam logic [2:0] CMD_READ = 3'b001;

    // Command FIFO: every accepted request (type and address), in request order
    logic cmd_we_mem [0:7];
    logic [23:0] cmd_addr_mem [0:7];
    logic [2:0] cmd_wr_ptr, cmd_rd_ptr;
    logic [3:0] cmd_count;

    // Write data FIFO: data and target half of each accepted write, until the MIG takes the beat.
    // It never holds more entries than the command FIFO, since a write command waits for its beat.
    logic [63:0] wdata_mem [0:7];
    logic whalf_mem [0:7];
    logic [2:0] wdata_wr_ptr, wdata_rd_ptr;
    logic [3:0] wdata_count;

    // Beats in the MIG write FIFO whose write command has not been issued yet
    logic [3:0] wr_credit;

    // Read tag FIFO: which 64-bit half of each returned MIG word belongs to the requester
    logic tag_mem [0:31];
    logic [4:0] tag_wr_ptr, tag_rd_ptr;
    logic [5:0] tag_count;

    wire req_fire = m_req_valid && m_req_ready;
    wire head_we = cmd_we_mem[cmd_rd_ptr];
    wire cmd_fire = app_en && app_rdy;
    wire beat_fire = app_wdf_wren && app_wdf_rdy;
    wire tag_pop = app_rd_data_valid;

    // Not ready only when the command FIFO or the read tag FIFO is full
    assign m_req_ready = !rst && (cmd_count != 4'd8) && (tag_count != 6'd32);
    assign idle = (cmd_count == 0) && (tag_count == 0);

    // Command stream: head of the command FIFO; a write also needs its beat already taken
    assign app_en = (cmd_count != 0) && (!head_we || wr_credit != 0);
    assign app_cmd = head_we ? CMD_WRITE : CMD_READ;
    assign app_addr = {1'b0, cmd_addr_mem[cmd_rd_ptr][23:1], 3'b000};

    // Data stream: head of the write data FIFO; mask bit 1 means the byte is not written
    assign app_wdf_wren = (wdata_count != 0);
    assign app_wdf_end = app_wdf_wren;
    assign app_wdf_data = {wdata_mem[wdata_rd_ptr], wdata_mem[wdata_rd_ptr]};
    assign app_wdf_mask = whalf_mem[wdata_rd_ptr] ? 16'h00FF : 16'hFF00;

    always_ff @(posedge clk) begin
        if (rst) begin
            cmd_wr_ptr <= 0;
            cmd_rd_ptr <= 0;
            cmd_count <= 0;
            wdata_wr_ptr <= 0;
            wdata_rd_ptr <= 0;
            wdata_count <= 0;
            wr_credit <= 0;
        end else begin
            if (req_fire) begin
                cmd_we_mem[cmd_wr_ptr] <= m_req_we;
                cmd_addr_mem[cmd_wr_ptr] <= m_req_addr;
                cmd_wr_ptr <= cmd_wr_ptr + 1'b1;
            end
            if (req_fire && m_req_we) begin
                wdata_mem[wdata_wr_ptr] <= m_req_wdata;
                whalf_mem[wdata_wr_ptr] <= m_req_addr[0];
                wdata_wr_ptr <= wdata_wr_ptr + 1'b1;
            end
            if (cmd_fire) cmd_rd_ptr <= cmd_rd_ptr + 1'b1;
            if (beat_fire) wdata_rd_ptr <= wdata_rd_ptr + 1'b1;
            cmd_count <= cmd_count + {3'b0, req_fire} - {3'b0, cmd_fire};
            wdata_count <= wdata_count + {3'b0, req_fire && m_req_we} - {3'b0, beat_fire};
            wr_credit <= wr_credit + {3'b0, beat_fire} - {3'b0, cmd_fire && head_we};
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
            if (req_fire && !m_req_we) begin
                tag_mem[tag_wr_ptr] <= m_req_addr[0];
                tag_wr_ptr <= tag_wr_ptr + 1'b1;
            end
            m_rsp_valid <= tag_pop;
            if (tag_pop) begin
                if (tag_mem[tag_rd_ptr]) m_rsp_rdata <= app_rd_data[127:64];
                else m_rsp_rdata <= app_rd_data[63:0];
                tag_rd_ptr <= tag_rd_ptr + 1'b1;
            end
            tag_count <= tag_count + {5'b0, req_fire && !m_req_we} - {5'b0, tag_pop};
        end
    end

    // app_rd_data_end is always high with a single 128-bit beat per command (4:1 DDR2 x16)
    wire unused_rd_end = app_rd_data_end;

endmodule
