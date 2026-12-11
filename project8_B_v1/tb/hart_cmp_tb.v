`timescale 1ns / 1ps
// Retire-trace + CPI harness for the baseline-vs-B_v1 regression
// (tb/run_pf_regress.sh). Same hart/memory wiring as tb.v, but memory size and
// timing are parameters, data memory is zero-initialised, and the retire
// trace is compact so two builds can be diffed.
module hart_cmp_tb #(
    parameter SIZE     = 8192,
    parameter LATENCY  = 4,
    parameter INTERVAL = 2,
    parameter MAXCYC   = 400000
) ();
    reg clk, rst;
    wire [31:0] imem_rdata, dmem_rdata, imem_raddr, dmem_addr, dmem_wdata;
    wire dmem_ren, dmem_wen, imem_ready, imem_ren, imem_valid, dmem_ready, dmem_valid;
    wire [3:0] dmem_mask;

    wire valid, trap, halt;
    wire [31:0] inst, rd_wdata, pc, next_pc, rs1_rdata, rs2_rdata;
    wire [4:0] rd_waddr, rs1_raddr, rs2_raddr;
    wire [31:0] r_dmem_addr, r_dmem_rdata, r_dmem_wdata;
    wire [3:0] r_dmem_mask;
    wire r_dmem_ren, r_dmem_wen;

    memory #(.SIZE(SIZE), .LATENCY(LATENCY), .INTERVAL(INTERVAL)) imem (
        .i_clk(clk), .i_rst(rst), .o_ready(imem_ready), .i_addr(imem_raddr),
        .i_ren(imem_ren), .i_wen(1'b0), .i_mask(4'b1111), .i_wdata(32'h0),
        .o_valid(imem_valid), .o_rdata(imem_rdata));

    memory #(.SIZE(SIZE), .LATENCY(LATENCY), .INTERVAL(INTERVAL)) dmem (
        .i_clk(clk), .i_rst(rst), .o_ready(dmem_ready), .i_addr(dmem_addr),
        .i_ren(dmem_ren), .i_wen(dmem_wen), .i_mask(dmem_mask), .i_wdata(dmem_wdata),
        .o_valid(dmem_valid), .o_rdata(dmem_rdata));

    hart #(.RESET_ADDR(32'h0)) dut (
        .i_clk(clk), .i_rst(rst),
        .i_imem_ready(imem_ready), .o_imem_raddr(imem_raddr), .o_imem_ren(imem_ren),
        .i_imem_valid(imem_valid), .i_imem_rdata(imem_rdata),
        .i_dmem_ready(dmem_ready), .o_dmem_addr(dmem_addr), .o_dmem_ren(dmem_ren),
        .o_dmem_wen(dmem_wen), .o_dmem_wdata(dmem_wdata), .o_dmem_mask(dmem_mask),
        .i_dmem_valid(dmem_valid), .i_dmem_rdata(dmem_rdata),
        .o_retire_valid(valid), .o_retire_inst(inst), .o_retire_trap(trap),
        .o_retire_halt(halt), .o_retire_rs1_raddr(rs1_raddr), .o_retire_rs1_rdata(rs1_rdata),
        .o_retire_rs2_raddr(rs2_raddr), .o_retire_rs2_rdata(rs2_rdata),
        .o_retire_rd_waddr(rd_waddr), .o_retire_rd_wdata(rd_wdata),
        .o_retire_dmem_addr(r_dmem_addr), .o_retire_dmem_ren(r_dmem_ren),
        .o_retire_dmem_wen(r_dmem_wen), .o_retire_dmem_mask(r_dmem_mask),
        .o_retire_dmem_wdata(r_dmem_wdata), .o_retire_dmem_rdata(r_dmem_rdata),
        .o_retire_pc(pc), .o_retire_next_pc(next_pc));

    always #5 clk = ~clk;

    integer cycles, retired, run, i, imem_reads;
    reg [1023:0] prog;
    initial begin
        clk = 1; rst = 0;
        for (i = 0; i < SIZE; i = i + 1) begin
            imem.mem[i] = 8'h00;
            dmem.mem[i] = 8'h00;
        end
        if (!$value$plusargs("prog=%s", prog)) begin
            $display("missing +prog=<file>");
            $finish;
        end
        $readmemh(prog, imem.mem);
        @(negedge clk); rst = 1;
        @(negedge clk);
        @(negedge clk);
        @(negedge clk); rst = 0;
        cycles = 0; retired = 0; run = 1; imem_reads = 0;
        while (run) begin
            @(posedge clk);
            cycles = cycles + 1;
            if (imem_ren & imem_ready) imem_reads = imem_reads + 1;
            if (valid) begin
                retired = retired + 1;
                $write("T %08h %08h %0d %08h %08h", pc, inst, rd_waddr, rd_wdata, next_pc);
                if (r_dmem_ren) $write(" L %08h %08h", r_dmem_addr, r_dmem_rdata);
                if (r_dmem_wen) $write(" S %08h %08h", r_dmem_addr, r_dmem_wdata);
                if (trap) $write(" TRAP");
                $display("");
                if (halt) run = 0;
            end
            if (cycles > MAXCYC) begin
                $display("TIMEOUT");
                run = 0;
            end
        end
        $display("RESULT cycles=%0d retired=%0d imem_reads=%0d CPI=%f", cycles, retired, imem_reads,
                 cycles / (1.0 * retired));
        $finish;
    end
endmodule
