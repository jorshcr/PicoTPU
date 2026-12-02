`timescale 1ns / 1ps
// InferenceCore running the real Tiny YOLOv2 (256 x 256, hardware/rtl/layer_table_256.mem)
// -> MemPort64ToMig -> MigUiModel with the full 128 MB (2^23 MIG words).
// Data (gitignored) comes from software/golden/gen_real_tests.py into sim/real_network:
// model_256.bin at its mapped addresses and one val2017 image prepared by int_ref.preprocess
// in FMAP_A. Every step's output is compared with int_ref.run_network at step_done, and the
// final 8 x 8 x 425 OUTPUT region at step 14. Reports cycles per step and in total, and the
// time at an 81.25 MHz MIG user clock. Without the data it prints SKIP and exits 0.
module InferenceCore_real_tb;
    localparam string DIR = "real_network/";
    localparam int NUM_STEPS = 15;
    localparam real UI_CLOCK_MHZ = 81.25;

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
    logic [63:0] expected [0:131071];
    longint step_cycles [0:NUM_STEPS-1];

    initial begin
        ext_req_addr[0] = 0; ext_req_addr[1] = 0;
        ext_req_wdata[0] = 0; ext_req_wdata[1] = 0;
    end

    InferenceCore #(.TABLE_FILE("../rtl/layer_table_256.mem"), .NUM_STEPS(NUM_STEPS)) dut (.*,
        .mem_idle(adapter_idle));
    MemPort64ToMig adapter (.idle(adapter_idle), .*);
    MigUiModel #(.MEM_WORDS(1 << 23)) mig (.*);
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

    initial begin
        longint cycles, step_start;
        int next_step, fd;
        fd = $fopen({DIR, "check.hex"}, "r");
        if (fd == 0) begin
            // Generated data is gitignored; a fresh clone has none, so skip rather than fail
            $display("SKIP: run gen_real_tests.py first");
            $finish;
        end
        $fclose(fd);
        $readmemh({DIR, "check.hex"}, check);
        $readmemh({DIR, "mem.hex"}, mig.mem);
        $display("loaded model and input image, starting the network");

        rst = 1;
        repeat (4) @(negedge clk);
        rst = 0;
        @(negedge clk);
        net_start = 1;
        @(negedge clk);
        net_start = 0;
        cycles = 0;
        step_start = 0;
        next_step = 0;
        while (!net_done) begin
            @(negedge clk);
            cycles++;
            if (cycles > 64'd2000000000) $fatal(1, "network timed out at step %0d", step_index);
            if (step_done) begin
                if (step_index != next_step) $fatal(1, "step %0d finished, expected %0d", step_index, next_step);
                check_step(next_step);
                step_cycles[next_step] = cycles - step_start;
                $display("PASS step %0d: %0d words match int_ref, %0d cycles (%.3f ms at %.2f MHz)",
                         next_step, check[2*next_step + 1], step_cycles[next_step],
                         step_cycles[next_step] / (UI_CLOCK_MHZ * 1000.0), UI_CLOCK_MHZ);
                $fflush();
                step_start = cycles;
                next_step++;
            end
        end
        if (net_error) $fatal(1, "net_error raised at step %0d", error_step);
        if (next_step != NUM_STEPS) $fatal(1, "only %0d of %0d steps finished", next_step, NUM_STEPS);
        $display("total %0d cycles, %.2f ms per frame at %.2f MHz", cycles,
                 cycles / (UI_CLOCK_MHZ * 1000.0), UI_CLOCK_MHZ);
        $display("PASS: real Tiny YOLOv2 matches int_ref.run_network at all %0d steps", NUM_STEPS);
        $finish;
    end
endmodule
