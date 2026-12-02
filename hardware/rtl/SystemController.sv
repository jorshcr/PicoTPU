`timescale 1ns / 1ps

// SystemController: the demo sequence on ui_clk. Waits for MIG calibration, the SCCB camera
// setup and the PC's MODEL_LOADED, then captures a frame (Ov7670Capture), converts it into the
// network input (FramePrep) and runs the network (InferenceCore) on button presses or UART
// START commands.
// Commands: UART START with its address field = mode: 1 MODEL_LOADED, 2 CAPTURE, 3 RUN,
// 4 CAPTURE_RUN (other modes are ignored). BTNC captures in READY and runs in CAPTURED;
// BTNU captures and runs in one press. RUN from READY runs on whatever input map is in DDR.
// Status byte for the bridge: [3:0] state code, or the error step while the error bit is set
// (0..14 network step, 15 capture error), [4] last run done without error, [5] error,
// [6] model loaded, [7] a prepared frame is waiting to run.
// Inputs: calib_done, sccb_done, debounced button levels, the bridge's start pulse and mode,
// and the capture, FramePrep and network status. Outputs: their start pulses, status, LEDs
// and the last run time in milliseconds as 4 BCD digits (saturates at 9999).
// Timing: one clock per command; the run time counts every clock from START_RUN to net_done.

module SystemController #(
    parameter int CLKS_PER_MS = 81250        // ui_clk 81.25 MHz
) (
    input  logic clk, rst,

    // Readiness
    input  logic calib_done,
    input  logic sccb_done,

    // Commands: debounced buttons and the UART bridge's START
    input  logic btnc_level, btnu_level,
    input  logic uart_start,
    input  logic [7:0] uart_mode,

    //-------------------------------------------//

    // Camera capture (Ov7670Capture) and FramePrep
    output logic capture_start,
    input  logic frame_done,                 // held until the next capture_start
    input  logic capture_error,
    output logic prep_start,
    input  logic prep_done,                  // held until the next prep_start

    // Network (InferenceCore)
    output logic net_start,
    input  logic net_done,                   // held until the next net_start, also on error
    input  logic net_error,
    input  logic [4:0] error_step,

    // Status
    output logic [3:0] state_code,
    output logic [7:0] status_byte,
    output logic [5:0] leds,                 // calib, model loaded, captured, running, done, error
    output logic [15:0] run_ms_bcd
);
    localparam logic [7:0] MODE_MODEL_LOADED = 8'd1, MODE_CAPTURE = 8'd2;
    localparam logic [7:0] MODE_RUN = 8'd3, MODE_CAPTURE_RUN = 8'd4;
    localparam logic [3:0] CAPTURE_ERROR_STEP = 4'd15;

    typedef enum logic [3:0] {
        INIT, WAIT_MODEL, READY, START_CAPTURE, WAIT_CAPTURE, START_PREP, WAIT_PREP,
        CAPTURED, START_RUN, WAIT_RUN, DONE
    } state_t;
    state_t state;

    logic btnc_prev, btnu_prev;
    logic model_loaded, frame_ready, run_after_prep, run_done, run_error;
    logic [3:0] error_step_latched;
    logic [16:0] ms_clocks;

    // Commands, each one clock long
    wire btnc_press = btnc_level && !btnc_prev;
    wire btnu_press = btnu_level && !btnu_prev;
    wire cmd_model_loaded = uart_start && uart_mode == MODE_MODEL_LOADED;
    wire cmd_capture = uart_start && uart_mode == MODE_CAPTURE;
    wire cmd_run = uart_start && uart_mode == MODE_RUN;
    wire cmd_capture_run = btnu_press || (uart_start && uart_mode == MODE_CAPTURE_RUN);

    // Output Function Logic Based on States
    assign capture_start = (state == START_CAPTURE);
    assign prep_start = (state == START_PREP);
    assign net_start = (state == START_RUN);
    assign state_code = state;
    assign status_byte = {frame_ready, model_loaded, run_error, run_done,
                          run_error ? error_step_latched : state_code};
    assign leds = {run_error, run_done, (state == START_RUN) || (state == WAIT_RUN), frame_ready,
                   model_loaded, calib_done};

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= INIT;
            btnc_prev <= 0;
            btnu_prev <= 0;
            model_loaded <= 0;
            frame_ready <= 0;
            run_after_prep <= 0;
            run_done <= 0;
            run_error <= 0;
            error_step_latched <= 0;
            ms_clocks <= 0;
            run_ms_bcd <= 0;
        end else begin
            btnc_prev <= btnc_level;
            btnu_prev <= btnu_level;
            // The PC may send MODEL_LOADED in any state (also again after a new upload)
            if (cmd_model_loaded) model_loaded <= 1;
            case (state)
                INIT: begin
                    // state transitions, DDR calibrated and the camera configured
                    if (calib_done && sccb_done) state <= WAIT_MODEL;
                end
                WAIT_MODEL: begin
                    // state transitions
                    if (model_loaded) state <= READY;
                end
                READY, CAPTURED: begin
                    // data path
                    run_after_prep <= cmd_capture_run;

                    // state transitions, BTNC captures in READY and runs in CAPTURED
                    if (cmd_capture || cmd_capture_run || (btnc_press && state == READY))
                        state <= START_CAPTURE;
                    else if (cmd_run || (btnc_press && state == CAPTURED))
                        state <= START_RUN;
                end
                START_CAPTURE: begin
                    // data path, results of the previous run are cleared
                    frame_ready <= 0;
                    run_done <= 0;
                    run_error <= 0;

                    // state transitions, Ov7670Capture is busy from the next clock
                    state <= WAIT_CAPTURE;
                end
                WAIT_CAPTURE: begin
                    // data path
                    if (frame_done && capture_error) begin
                        run_error <= 1;
                        error_step_latched <= CAPTURE_ERROR_STEP;
                    end

                    // state transitions
                    if (frame_done && capture_error) state <= DONE;
                    else if (frame_done) state <= START_PREP;
                end
                START_PREP: begin
                    // state transitions, FramePrep is busy from the next clock
                    state <= WAIT_PREP;
                end
                WAIT_PREP: begin
                    // data path
                    if (prep_done) frame_ready <= 1;

                    // state transitions
                    if (prep_done && run_after_prep) state <= START_RUN;
                    else if (prep_done) state <= CAPTURED;
                end
                START_RUN: begin
                    // data path, the run time restarts from zero
                    frame_ready <= 0;
                    run_done <= 0;
                    run_error <= 0;
                    ms_clocks <= 0;
                    run_ms_bcd <= 0;

                    // state transitions, NetworkController leaves DONE on this clock
                    state <= WAIT_RUN;
                end
                WAIT_RUN: begin
                    // data path, millisecond count in BCD for the display
                    if (ms_clocks == 17'(CLKS_PER_MS - 1)) begin
                        ms_clocks <= 0;
                        run_ms_bcd <= bcd_increment(run_ms_bcd);
                    end else begin
                        ms_clocks <= ms_clocks + 1'b1;
                    end
                    if (net_done) begin
                        run_done <= !net_error;
                        run_error <= net_error;
                        error_step_latched <= error_step[3:0];
                    end

                    // state transitions
                    if (net_done) state <= DONE;
                end
                DONE: begin
                    // state transitions, the status bits hold the result in READY
                    state <= READY;
                end
                default: state <= INIT;
            endcase
        end
    end

    // Four-digit BCD counter step, held at 9999
    function automatic logic [15:0] bcd_increment(input logic [15:0] v);
        logic [15:0] r;
        r = v;
        if (v == 16'h9999) return v;
        for (int d = 0; d < 4; d++) begin
            if (r[4*d +: 4] == 4'd9) begin
                r[4*d +: 4] = 4'd0;
            end else begin
                r[4*d +: 4] = r[4*d +: 4] + 1'b1;
                break;
            end
        end
        return r;
    endfunction

endmodule
