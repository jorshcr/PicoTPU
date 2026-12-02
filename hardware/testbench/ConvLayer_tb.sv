`timescale 1ns / 1ps
// ConvLayerTop -> MemArbiter (port 0; ports 1 to 3 idle) -> MemPort64ToMig -> MigUiModel,
// against software/golden/int_ref.py fixtures.
// For each case in data/conv_layer/cases.txt: reset, load DDR, run the layer, wait for the
// adapter to drain, then compare the output region (plus one guard word each side) word by
// word. This is also LayerController's testbench.
module ConvLayer_tb;
    logic clk = 0, rst = 1;
    logic [8:0] x_in = 0, y_in = 0;
    logic [10:0] d_in = 0, d_out = 0;
    logic k3 = 0, act = 0;
    logic [3:0] shift = 0;
    logic [23:0] in_base = 0, out_base = 0, w_base = 0, b_base = 0;
    logic layer_start = 0, layer_ack = 0;
    wire layer_done, layer_error;

    // Conv layer side of the arbiter (requester 0)
    wire conv_req_valid, conv_req_we;
    wire [23:0] conv_req_addr;
    wire [63:0] conv_req_wdata;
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

    logic [31:0] cfg [0:12];
    logic [63:0] expected [0:16383];
    int passed = 0;

    ConvLayerTop dut (.*,
        .m_req_valid(conv_req_valid), .m_req_we(conv_req_we), .m_req_addr(conv_req_addr),
        .m_req_wdata(conv_req_wdata), .m_req_ready(req_ready[0]),
        .m_rsp_valid(rsp_valid[0]), .m_rsp_rdata(rsp_rdata));
    always_comb begin
        req_addr[0] = conv_req_addr;
        req_wdata[0] = conv_req_wdata;
        for (int i = 1; i < 4; i++) begin
            req_addr[i] = '0;
            req_wdata[i] = '0;
        end
    end
    MemArbiter arbiter (.*,
        .req_valid({3'b000, conv_req_valid}), .req_we({3'b000, conv_req_we}));
    MemPort64ToMig adapter (.idle(adapter_idle), .*);
    MigUiModel mig (.*);
    always #5 clk = ~clk;
    always @(negedge clk) if (rsp_valid[3:1] != 0) $fatal(1, "Response routed to an idle arbiter port");

    task automatic run_case(input string name);
        string dir;
        longint cycles;
        int check_base, check_words, errors;
        logic [63:0] got;
        dir = {"../testbench/data/conv_layer/", name, "/"};
        for (int i = 0; i < 65536; i++) mig.mem[i] = '0;
        $readmemh({dir, "mem.hex"}, mig.mem);
        $readmemh({dir, "cfg.hex"}, cfg);
        check_base = cfg[11];
        check_words = cfg[12];
        if (check_words > 16384) $fatal(1, "%s: expected region too large", name);
        $readmemh({dir, "expected.hex"}, expected, 0, check_words - 1);

        rst = 1;
        repeat (4) @(negedge clk);
        rst = 0;
        y_in = cfg[0]; x_in = cfg[1]; d_in = cfg[2]; d_out = cfg[3];
        k3 = cfg[4][0]; shift = cfg[5][3:0]; act = cfg[6][0];
        in_base = cfg[7]; out_base = cfg[8]; w_base = cfg[9]; b_base = cfg[10];
        @(negedge clk);
        layer_start = 1;
        @(negedge clk);
        layer_start = 0;
        cycles = 1;
        while (!layer_done) begin
            @(negedge clk);
            cycles++;
            if (cycles > 20000000) $fatal(1, "%s: layer timed out", name);
        end
        if (layer_error) $fatal(1, "%s: layer_error raised", name);
        while (!adapter_idle) @(negedge clk);
        // layer_done holds until acknowledged
        repeat (2) begin
            @(negedge clk);
            if (!layer_done) $fatal(1, "%s: layer_done dropped before layer_ack", name);
        end
        layer_ack = 1;
        @(negedge clk);
        layer_ack = 0;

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

    initial begin
        int fd, n;
        string name;
        fd = $fopen("../testbench/data/conv_layer/cases.txt", "r");
        if (fd == 0) $fatal(1, "cases.txt not found");
        while (!$feof(fd)) begin
            n = $fscanf(fd, "%s\n", name);
            if (n == 1) run_case(name);
        end
        $fclose(fd);
        $display("PASS: all %0d conv layer cases match int_ref.py", passed);
        $finish;
    end
endmodule
