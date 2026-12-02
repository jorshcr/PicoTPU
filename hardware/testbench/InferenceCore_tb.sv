`timescale 1ns / 1ps
// InferenceCore (reduced network) -> MemPort64ToMig -> MigUiModel, against int_ref.py
// fixtures from software/golden/gen_net_tests.py (data/network).
// Loads the input map and model, runs all 15 steps, and at every step_done (the step's
// output is in DDR, before the ping-pong buffer is reused) compares that step's output
// region with int_ref, so a mismatch is reported at the first step that differs.
// Step 14 writes the final OUTPUT region. Then a pool row is given stride 3 in the ROM and
// the run must stop with net_error and error_step at that row. Ports 2 and 3 stay idle.
module InferenceCore_tb;
    localparam string DIR = "../testbench/data/network/";
    localparam int NUM_STEPS = 15;
    localparam int BAD_STEP = 3;

    logic clk = 0, rst = 1;
    logic net_start = 0;
    wire net_done, net_error, step_done;
    wire [4:0] error_step, step_index;
    logic [1:0] ext_req_valid = 0, ext_req_we = 0;
    logic [23:0] ext_req_addr [0:1];
    logic [63:0] ext_req_wdata [0:1];
    wire [1:0] ext_req_ready, ext_rsp_valid;
    wire [63:0] ext_rsp_rdata;
    wire m_req_valid, m_req_we, m_req_ready, m_rsp_valid, adapter_idle;
    wire [23:0] m_req_addr;
    wire [63:0] m_req_wdata, m_rsp_rdata;
    wire [26:0] app_addr;
    wire [2:0] app_cmd;
    wire app_en, app_rdy, app_wdf_end, app_wdf_wren, app_wdf_rdy;
    wire app_rd_data_valid, app_rd_data_end;
    wire [127:0] app_wdf_data, app_rd_data;
    wire [15:0] app_wdf_mask;

    logic [31:0] check [0:2*NUM_STEPS-1];
    logic [63:0] expected [0:4095];

    initial begin
        ext_req_addr[0] = 0; ext_req_addr[1] = 0;
        ext_req_wdata[0] = 0; ext_req_wdata[1] = 0;
    end

    InferenceCore #(.TABLE_FILE({DIR, "layer_table.mem"}), .NUM_STEPS(NUM_STEPS)) dut (.*,
        .mem_idle(adapter_idle));
    MemPort64ToMig adapter (.idle(adapter_idle), .*);
    MigUiModel mig (.*);
    always #5 clk = ~clk;
    always @(negedge clk) if (ext_rsp_valid != 0) $fatal(1, "Response routed to an idle external port");

    function automatic logic [63:0] ddr_word(input int a);
        if (a % 2) return mig.mem[a / 2][127:64];
        return mig.mem[a / 2][63:0];
    endfunction

    // Compare one step's output region with int_ref; $fatal names the first step that differs
    task automatic check_step(input int s);
        int base, words, errors;
        base = check[2*s];
        words = check[2*s + 1];
        $readmemh($sformatf("%sstep_%02d.hex", DIR, s), expected, 0, words - 1);
        errors = 0;
        for (int i = 0; i < words; i++) begin
            if (ddr_word(base + i) !== expected[i]) begin
                if (errors < 5)
                    $display("FAIL step %0d word %0d (addr %h): expected %h got %h",
                             s, i, base + i, expected[i], ddr_word(base + i));
                errors++;
            end
        end
        if (errors != 0)
            $fatal(1, "FAIL: first mismatching step is %0d (%0d of %0d words differ)", s, errors, words);
    endtask

    task automatic start_net();
        rst = 1;
        repeat (4) @(negedge clk);
        rst = 0;
        @(negedge clk);
        net_start = 1;
        @(negedge clk);
        net_start = 0;
    endtask

    initial begin
        longint cycles, step_start;
        int next_step;
        for (int i = 0; i < 65536; i++) mig.mem[i] = '0;
        $readmemh({DIR, "mem.hex"}, mig.mem);
        $readmemh({DIR, "check.hex"}, check);

        start_net();
        cycles = 0;
        step_start = 0;
        next_step = 0;
        while (!net_done) begin
            @(negedge clk);
            cycles++;
            if (cycles > 50000000) $fatal(1, "network timed out at step %0d", step_index);
            if (step_done) begin
                if (step_index != next_step) $fatal(1, "step %0d finished, expected %0d", step_index, next_step);
                check_step(next_step);
                $display("PASS step %0d: %0d words match int_ref, %0d cycles", next_step,
                         check[2*next_step + 1], cycles - step_start);
                step_start = cycles;
                next_step++;
            end
        end
        if (net_error) $fatal(1, "net_error raised at step %0d", error_step);
        if (next_step != NUM_STEPS) $fatal(1, "only %0d of %0d steps finished", next_step, NUM_STEPS);
        $display("PASS network: %0d steps match int_ref.py, %0d cycles", NUM_STEPS, cycles);

        // An invalid row (pool stride 3) stops the run with its index in error_step
        dut.controller.table_rom[BAD_STEP][97:96] = 2'd3;
        start_net();
        cycles = 0;
        while (!net_done) begin
            @(negedge clk);
            cycles++;
            if (cycles > 50000000) $fatal(1, "error run timed out");
        end
        if (!net_error || error_step != BAD_STEP)
            $fatal(1, "bad row: net_error %0d error_step %0d, expected 1 and %0d", net_error, error_step, BAD_STEP);
        repeat (3) @(negedge clk);
        if (!net_done || !net_error) $fatal(1, "error status not held");
        $display("PASS error: invalid row %0d stops the network with net_error", BAD_STEP);
        $display("PASS: reduced network matches int_ref.py at all %0d steps", NUM_STEPS);
        $finish;
    end
endmodule
