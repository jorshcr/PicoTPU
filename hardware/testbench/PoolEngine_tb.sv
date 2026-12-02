`timescale 1ns / 1ps
// PoolEngine -> MemArbiter (port 1; ports 0, 2, 3 idle) -> MemPort64ToMig -> MigUiModel,
// against software/golden/int_ref.py fixtures from gen_pool_tests.py.
// For each case in data/pool/cases.txt: reset, load DDR, run the pool, wait for the adapter
// to drain, then compare the output region (plus one guard word each side) word by word.
// Then checks that invalid configs raise layer_error with layer_done.
module PoolEngine_tb;
    logic clk = 0, rst = 1;
    logic [8:0] x_in = 0, y_in = 0;
    logic [10:0] d_in = 0;
    logic [1:0] pool_stride = 0;
    logic [23:0] in_base = 0, out_base = 0;
    logic layer_start = 0, layer_ack = 0;
    wire layer_done, layer_error;

    // Pool side of the arbiter (requester 1)
    wire pool_req_valid, pool_req_we;
    wire [23:0] pool_req_addr;
    wire [63:0] pool_req_wdata;
    wire [3:0] req_ready, rsp_valid;
    wire [63:0] rsp_rdata;
    logic [23:0] req_addr [0:3];
    logic [63:0] req_wdata [0:3];
    wire m_req_valid, m_req_we, m_req_ready, m_rsp_valid, adapter_idle;
    wire [23:0] m_req_addr;
    wire [63:0] m_req_wdata, m_rsp_rdata;
    wire [26:0] app_addr;
    wire [2:0] app_cmd;
    wire app_en, app_rdy, app_wdf_end, app_wdf_wren, app_wdf_rdy;
    wire app_rd_data_valid, app_rd_data_end;
    wire [127:0] app_wdf_data, app_rd_data;
    wire [15:0] app_wdf_mask;

    logic [31:0] cfg [0:7];
    logic [63:0] expected [0:16383];
    int passed = 0;

    PoolEngine dut (.*,
        .m_req_valid(pool_req_valid), .m_req_we(pool_req_we), .m_req_addr(pool_req_addr),
        .m_req_wdata(pool_req_wdata), .m_req_ready(req_ready[1]),
        .m_rsp_valid(rsp_valid[1]), .m_rsp_rdata(rsp_rdata));
    always_comb begin
        for (int i = 0; i < 4; i++) begin
            req_addr[i] = '0;
            req_wdata[i] = '0;
        end
        req_addr[1] = pool_req_addr;
        req_wdata[1] = pool_req_wdata;
    end
    MemArbiter arbiter (.*,
        .req_valid({2'b00, pool_req_valid, 1'b0}), .req_we({2'b00, pool_req_we, 1'b0}));
    MemPort64ToMig adapter (.idle(adapter_idle), .*);
    MigUiModel mig (.*);
    always #5 clk = ~clk;
    always @(negedge clk)
        if (rsp_valid[0] || rsp_valid[3:2] != 0) $fatal(1, "Response routed to an idle arbiter port");

    task automatic pulse_start();
        @(negedge clk);
        layer_start = 1;
        @(negedge clk);
        layer_start = 0;
    endtask

    task automatic ack_layer();
        layer_ack = 1;
        @(negedge clk);
        layer_ack = 0;
    endtask

    task automatic run_case(input string name);
        string dir;
        longint cycles;
        int check_base, check_words, errors;
        logic [63:0] got;
        dir = {"../testbench/data/pool/", name, "/"};
        for (int i = 0; i < 65536; i++) mig.mem[i] = '0;
        $readmemh({dir, "mem.hex"}, mig.mem);
        $readmemh({dir, "cfg.hex"}, cfg);
        check_base = cfg[6];
        check_words = cfg[7];
        if (check_words > 16384) $fatal(1, "%s: expected region too large", name);
        $readmemh({dir, "expected.hex"}, expected, 0, check_words - 1);

        rst = 1;
        repeat (4) @(negedge clk);
        rst = 0;
        y_in = cfg[0]; x_in = cfg[1]; d_in = cfg[2]; pool_stride = cfg[3][1:0];
        in_base = cfg[4]; out_base = cfg[5];
        pulse_start();
        cycles = 1;
        while (!layer_done) begin
            @(negedge clk);
            cycles++;
            if (cycles > 5000000) $fatal(1, "%s: pool timed out", name);
        end
        if (layer_error) $fatal(1, "%s: layer_error raised", name);
        while (!adapter_idle) @(negedge clk);
        // layer_done holds until acknowledged
        repeat (2) begin
            @(negedge clk);
            if (!layer_done) $fatal(1, "%s: layer_done dropped before layer_ack", name);
        end
        ack_layer();
        if (layer_done) $fatal(1, "%s: layer_done still high after layer_ack", name);

        errors = 0;
        for (int i = 0; i < check_words; i++) begin
            int a;
            a = check_base + i;
            if (a % 2) got = mig.mem[a / 2][127:64];
            else got = mig.mem[a / 2][63:0];
            if (got !== expected[i]) begin
                if (errors < 5)
                    $display("FAIL %s word %0d (addr %0d): expected %h got %h",
                             name, i, a, expected[i], got);
                errors++;
            end
        end
        if (errors != 0) $fatal(1, "FAIL %s: %0d of %0d words differ", name, errors, check_words);
        $display("PASS %s: %0d output words, %0d cycles", name, check_words - 2, cycles);
        passed++;
    endtask

    // A rejected config must raise layer_done and layer_error without touching memory
    task automatic check_rejected(input string name, input int h, input int w, input int stride);
        rst = 1;
        repeat (4) @(negedge clk);
        rst = 0;
        y_in = h; x_in = w; d_in = 4; pool_stride = stride;
        in_base = 1; out_base = 101;
        pulse_start();
        repeat (4) @(negedge clk);
        if (!layer_done || !layer_error) $fatal(1, "%s: config not rejected", name);
        if (!adapter_idle) $fatal(1, "%s: memory request issued on a rejected config", name);
        ack_layer();
        if (layer_done || layer_error) $fatal(1, "%s: error not cleared by layer_ack", name);
        $display("PASS %s: rejected with layer_error", name);
        passed++;
    endtask

    initial begin
        int fd, n;
        string name;
        fd = $fopen("../testbench/data/pool/cases.txt", "r");
        if (fd == 0) $fatal(1, "cases.txt not found");
        while (!$feof(fd)) begin
            n = $fscanf(fd, "%s\n", name);
            if (n == 1) run_case(name);
        end
        $fclose(fd);
        check_rejected("reject_stride3", 4, 4, 3);
        check_rejected("reject_stride0", 4, 4, 0);
        check_rejected("reject_s2_h1", 1, 8, 2);
        $display("PASS: all %0d pool cases match int_ref.py", passed);
        $finish;
    end
endmodule
