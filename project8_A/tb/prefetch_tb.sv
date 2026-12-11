`timescale 1ns/1ps
module prefetch_tb #(parameter LATENCY = 6);
    reg clk = 0, rst = 1, ren = 0;
    reg [31:0] addr = 0;
    wire ready, send, valid, busy;
    wire [31:0] maddr, rdata, data;
    always #5 clk = ~clk;

    cache #(.INSTRUCTION_PREFETCH(1)) dut (
        .i_clk(clk), .i_rst(rst), .i_mem_ready(ready), .i_mem_valid(valid),
        .i_mem_rdata(rdata), .o_mem_addr(maddr), .o_mem_ren(send),
        .o_mem_wen(), .o_mem_wdata(), .o_busy(busy), .i_req_addr(addr),
        .i_req_ren(ren), .i_req_wen(1'b0), .i_req_wdata(32'd0),
        .i_req_mask(4'hf), .o_res_rdata(data)
    );
    memory #(.SIZE(2048), .LATENCY(LATENCY), .INTERVAL(2)) mem (
        .i_clk(clk), .i_rst(rst), .o_ready(ready), .i_addr(maddr),
        .i_ren(send), .i_wen(1'b0), .i_mask(4'hf), .i_wdata(32'd0),
        .o_valid(valid), .o_rdata(rdata), .o_wdone(), .o_addr()
    );

    function automatic [31:0] expected(input integer a);
        expected = 32'hbade0000 ^ a;
    endfunction

    integer reads[0:127];
    integer j;
    always @(posedge clk) begin
        if (rst) begin
            for (j = 0; j < 128; j = j+1) reads[j] <= 0;
        end else if (send) begin
            if (!ready || maddr[1:0] !== 0 || maddr >= 2048)
                $fatal(1, "illegal request: %h", maddr);
            if (maddr[3:2] !== (reads[maddr>>4] % 4))
                $fatal(1, "wrong refill word: %h", maddr);
            reads[maddr>>4] <= reads[maddr>>4] + 1;
        end
    end

    task automatic reset_cache;
        rst = 1; ren = 0;
        repeat (2) @(negedge clk);
        rst = 0;
    endtask

    // The hart pulses ren once and holds the address until completion.
    task automatic fetch(input integer a, input bit must_hit);
        bit stalled;
        addr = a; ren = 1; #1;
        stalled = busy;
        if (must_hit && busy !== 1'b0) $fatal(1, "blocked hit: %h", a);
        if (stalled) begin
            @(negedge clk); ren = 0; #1;
            while (busy) @(negedge clk);
        end
        if (data !== expected(a))
            $fatal(1, "addr=%h expected=%h got=%h", a, expected(a), data);
        @(negedge clk); ren = 0;
    endtask

    integer i, n;
    initial begin
        for (i = 0; i < 2048; i = i+4)
            {mem.mem[i+3], mem.mem[i+2], mem.mem[i+1], mem.mem[i]} = expected(i);
        @(negedge clk);
        for (n = 0; n <= 4; n = n+1) begin
            reset_cache();
            fetch(4, 0);
            if (reads[1] != 0) $fatal(1, "nonzero offset triggered prefetch");
            fetch(0, 1);
            while (reads[1] < n) @(negedge clk);
            fetch('h80, 0);
            fetch('h8c, 1);
            fetch('h94, 0);
            if (reads[1] != n || reads[8] != 4 || reads[9] != 4)
                $fatal(1, "bad priority/coalescing at cancellation cut %d", n);
        end

        reset_cache();
        fetch('h1f4, 0);
        fetch('h1f0, 1); // next set wraps from 31 to 0; tag must carry
        fetch('h1fc, 1);
        fetch('h1f0, 1); // repeat trigger during fill
        fetch('h208, 0); // join in flight; promote only on demand
        fetch('h204, 1);
        fetch('h1f0, 1); // target already resident
        repeat (20) @(negedge clk);
        if (reads[32] != 4) $fatal(1, "redundant wraparound target");
        fetch('h200, 1);
        repeat (20) @(negedge clk);
        fetch('h200, 1); // target buffered; must not read it again
        fetch('h21c, 1);
        if (reads[33] != 4) $fatal(1, "redundant buffered target");

        fetch('h210, 1);
        while (reads[34] == 0) @(negedge clk);
        reset_cache(); // memory and cache synchronously drop outstanding work
        fetch('h228, 0);
        if (reads[34] != 4) $fatal(1, "stale state survived reset");

        reset_cache();
        fetch(4, 0);
        fetch('h204, 0); // both ways of set zero now occupied
        fetch('h3f4, 0);
        fetch(0, 1);
        while (reads[1] == 0) @(negedge clk);
        fetch('h3f0, 1); // new trigger while the old target is incomplete
        repeat (30) @(negedge clk);
        if (reads[1] != 1 || reads[64] != 4) $fatal(1, "failed to retarget");
        fetch(4, 1);
        fetch('h204, 1); // speculation alone must not evict either way
        fetch('h40c, 1); // now allocate; 0x204 was MRU
        fetch('h204, 1);
        fetch(4, 0);
        if (reads[0] != 8) $fatal(1, "promotion violated replacement policy");
        $display("PASS: sequential prefetch, latency=%0d", LATENCY);
        $finish;
    end
    initial #30000 $fatal(1, "prefetch test timed out");
endmodule
