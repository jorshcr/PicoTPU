`timescale 1ns / 1ps

// Ov7670Sccb: write-only SCCB master that loads the OV7670 register table once after reset.
// Table: $readmemh ROM (TABLE_FILE), one {register, value} entry of 16 bits per line, ended by
// 16'hFFFF. Each entry is one 3-phase write: start, ID byte 0x42 (write), register, value, each
// byte followed by a don't-care bit during which SIO_D is released, then stop.
// SIO_C is driven push-pull (SCCB allows this for a single master). SIO_D is driven for start,
// stop and data bits and released (siod_oe = 0, board pull-up) for the don't-care bits and idle.
// One bit is 4 quarter periods; every pin change is on a quarter boundary: SIO_C falls at the
// start of quarter 0, SIO_D changes at the start of quarter 1, SIO_C rises at the start of
// quarter 2 (camera samples) and stays high through quarter 3.
// Inputs: clk (ui_clk), rst. Outputs: sioc, siod_out/siod_oe, done (table finished, held),
// entries_sent.
// Timing: STARTUP_CLKS after reset before the first write, RESET_WAIT_CLKS after a write of COM7
// with bit 7 set (soft reset), 4 quarter periods of bus-free time between writes; a write is
// 29 bit times (start + 27 bits + stop). Defaults at 81.25 MHz: 100 kHz SIO_C, 10 ms waits, the
// 169-entry table takes about 70 ms.

module Ov7670Sccb #(
    parameter string TABLE_FILE = "ov7670_rgb565_vga.mem",
    parameter int QUARTER_CLKS = 203,       // 2.5 us: SIO_C at 100 kHz
    parameter int STARTUP_CLKS = 812500,    // 10 ms after reset (datasheet: 1 ms after power-up)
    parameter int RESET_WAIT_CLKS = 812500  // 10 ms after the soft reset write
) (
    input  logic clk, rst,

    // Status
    output logic done,
    output logic [7:0] entries_sent,

    //-------------------------------------------//

    // SCCB pins
    output logic sioc,
    output logic siod_out,
    output logic siod_oe
);
    localparam logic [7:0] WRITE_ID = 8'h42;
    localparam logic [7:0] COM7 = 8'h12;

    typedef enum logic [2:0] {
        POWER_UP, LOAD_ENTRY, CHECK_ENTRY, START_COND, SEND_BITS, STOP_COND, BUS_FREE, DONE
    } state_t;
    state_t state;

    logic [15:0] table_rom [0:255];
    initial $readmemh(TABLE_FILE, table_rom);

    logic [7:0] entry_index;
    logic [15:0] entry;
    logic [23:0] wait_count;
    logic [7:0] quarter_count;
    logic [1:0] phase;
    logic [1:0] byte_index;
    logic [3:0] bit_index;               // 0..7 data bits MSB first, 8 the don't-care bit
    logic [7:0] shift_byte;

    wire quarter_tick = (quarter_count == 8'(QUARTER_CLKS - 1));
    wire bit_end = quarter_tick && phase == 2'd3;
    wire [7:0] entry_reg = entry[15:8];
    wire [7:0] entry_value = entry[7:0];
    wire is_soft_reset = (entry_reg == COM7) && entry_value[7];

    // Output Function Logic Based on States
    assign done = (state == DONE);

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= POWER_UP;
            entry_index <= 0;
            entry <= 0;
            entries_sent <= 0;
            wait_count <= 24'(STARTUP_CLKS);
            quarter_count <= 0;
            phase <= 0;
            byte_index <= 0;
            bit_index <= 0;
            shift_byte <= 0;
            sioc <= 1;
            siod_out <= 1;
            siod_oe <= 0;
        end else begin
            // quarter-period timer, runs in the bus states
            if (quarter_tick) quarter_count <= 0;
            else quarter_count <= quarter_count + 1'b1;
            if (quarter_tick) phase <= phase + 1'b1;

            case (state)
                POWER_UP, BUS_FREE: begin
                    // data path, bus idle: SIO_C high, SIO_D released
                    sioc <= 1;
                    siod_oe <= 0;
                    if (wait_count != 0) wait_count <= wait_count - 1'b1;

                    // state transitions
                    if (wait_count == 0) state <= LOAD_ENTRY;
                end
                LOAD_ENTRY: begin
                    // data path, one-cycle ROM read
                    entry <= table_rom[entry_index];

                    // state transitions
                    state <= CHECK_ENTRY;
                end
                CHECK_ENTRY: begin
                    // data path, start condition begins at quarter 0 with SIO_D high
                    quarter_count <= 0;
                    phase <= 0;
                    siod_out <= 1;
                    siod_oe <= 1;

                    // state transitions
                    if (entry == 16'hFFFF) state <= DONE;
                    else state <= START_COND;
                end
                START_COND: begin
                    // data path, SIO_D falls while SIO_C is high, then SIO_C falls
                    if (quarter_tick && phase == 2'd0) siod_out <= 0;
                    if (quarter_tick && phase == 2'd2) sioc <= 0;
                    byte_index <= 0;
                    bit_index <= 0;
                    shift_byte <= WRITE_ID;

                    // state transitions
                    if (bit_end) state <= SEND_BITS;
                end
                SEND_BITS: begin
                    // data path, SIO_D changes a quarter after SIO_C falls, SIO_C high in 2 and 3
                    if (phase == 2'd0 && quarter_tick) siod_oe <= (bit_index != 4'd8);
                    if (phase == 2'd0 && quarter_tick) siod_out <= shift_byte[7];
                    if (phase == 2'd1 && quarter_tick) sioc <= 1;
                    if (bit_end) sioc <= 0;
                    if (bit_end && bit_index != 4'd8) shift_byte <= {shift_byte[6:0], 1'b0};
                    if (bit_end && bit_index != 4'd8) bit_index <= bit_index + 1'b1;
                    if (bit_end && bit_index == 4'd8) begin
                        bit_index <= 0;
                        byte_index <= byte_index + 1'b1;
                        if (byte_index == 2'd0) shift_byte <= entry_reg;
                        else shift_byte <= entry_value;
                    end

                    // state transitions, after the third don't-care bit
                    if (bit_end && bit_index == 4'd8 && byte_index == 2'd2) state <= STOP_COND;
                end
                STOP_COND: begin
                    // data path, SIO_C is already low: SIO_D low, SIO_C rises, then SIO_D rises
                    if (phase == 2'd0 && quarter_tick) begin
                        siod_out <= 0;
                        siod_oe <= 1;
                    end
                    if (phase == 2'd1 && quarter_tick) sioc <= 1;
                    if (phase == 2'd2 && quarter_tick) siod_out <= 1;
                    if (bit_end) begin
                        entry_index <= entry_index + 1'b1;
                        entries_sent <= entries_sent + 1'b1;
                        if (is_soft_reset) wait_count <= 24'(RESET_WAIT_CLKS);
                        else wait_count <= 24'(4 * QUARTER_CLKS);
                    end

                    // state transitions
                    if (bit_end) state <= BUS_FREE;
                end
                DONE: begin
                    // data path, bus idle
                    sioc <= 1;
                    siod_oe <= 0;
                end
                default: state <= POWER_UP;
            endcase
        end
    end

endmodule
