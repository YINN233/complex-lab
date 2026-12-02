`timescale 1ns / 1ps

// Unit test for the Sv32 page table walker.
//
// The walker is driven with hand made virtual addresses, and a modelled
// physical memory holds a small page table. Every pointer rule and permission
// rule of privileged spec 4.3.2 can therefore be checked without booting the
// monitor. Physical memory is one 64 KiB window with a single cycle ack, which
// matches the way the SRAM controller and the UART answer on the real bus.
module tb_lab6_mmu;

  localparam logic [31:0] ROOT_PA = 32'h8000_2000;
  localparam logic [31:0] LEAF_PA = 32'h8000_3000;
  localparam logic [31:0] PAGE_0  = 32'h8000_5000;
  localparam logic [31:0] PAGE_1  = 32'h8000_6000;
  localparam logic [31:0] PAGE_2  = 32'h8000_7000;

  logic clk = 0;
  logic rst = 1;
  always #50 clk = ~clk;

  // Request side.
  logic        wb_cyc = 0, wb_stb = 0, wb_we = 0, fetch = 0;
  logic [31:0] wb_adr = 0, wb_dat = 0;
  logic [ 3:0] wb_sel = 4'hf;
  logic        wb_ack, wb_err;
  logic [31:0] wb_rdata;

  // Translation control.
  logic        sv32 = 1, priv = 0;
  logic [21:0] satp_ppn = ROOT_PA[31:12];

  // Physical side.
  logic        phy_cyc, phy_stb, phy_we, phy_ack;
  logic [31:0] phy_adr, phy_wdata, phy_rdata;
  logic [ 3:0] phy_sel;

  lab6_mmu dut (
      .clk_i(clk),
      .rst_i(rst),
      .sv32_i(sv32),
      .priv_i(priv),
      .satp_ppn_i(satp_ppn),
      .wb_cyc_i(wb_cyc),
      .wb_stb_i(wb_stb),
      .wb_we_i(wb_we),
      .wb_adr_i(wb_adr),
      .wb_dat_i(wb_dat),
      .wb_sel_i(wb_sel),
      .fetch_i(fetch),
      .wb_ack_o(wb_ack),
      .wb_err_o(wb_err),
      .wb_dat_o(wb_rdata),
      .phy_cyc_o(phy_cyc),
      .phy_stb_o(phy_stb),
      .phy_we_o(phy_we),
      .phy_adr_o(phy_adr),
      .phy_dat_o(phy_wdata),
      .phy_sel_o(phy_sel),
      .phy_ack_i(phy_ack),
      .phy_dat_i(phy_rdata)
  );

  logic [31:0] memory[0:16383];
  logic [31:0] memory_rdata;
  logic [31:0] reached;

  always_ff @(posedge clk) begin
    phy_ack <= 1'b0;
    if (phy_cyc && phy_stb) begin
      if (phy_we) memory[phy_adr[15:2]] <= phy_wdata;
      else memory_rdata <= memory[phy_adr[15:2]];
      phy_ack  <= 1'b1;
      reached  <= phy_adr;
    end
  end
  assign phy_rdata = memory_rdata;

  // ---------------------------------------------------------------- test tasks
  task automatic access(input logic [31:0]  va,
                        input logic         is_write,
                        input logic         is_fetch,
                        output logic [31:0] data,
                        output logic        fault);
    @(negedge clk);
    wb_cyc = 1;
    wb_stb = 1;
    wb_we  = is_write;
    fetch  = is_fetch;
    wb_adr = va;
    wb_dat = 32'hc0de_0000 | va[15:0];
    wb_sel = 4'hf;
    while (!wb_ack) @(negedge clk);
    data  = wb_rdata;
    fault = wb_err;
    @(negedge clk);
    wb_cyc = 0;
    wb_stb = 0;
    @(negedge clk);
  endtask

  task automatic check_ok(input string        what,
                          input logic [31:0]  va,
                          input logic         is_write,
                          input logic         is_fetch,
                          input logic [31:0]  expect_pa);
    logic [31:0] data;
    logic        fault;
    access(va, is_write, is_fetch, data, fault);
    if (fault) begin
      $display("FAIL %s: unexpected page fault on va=%08h", what, va);
      $fatal;
    end
    if (reached !== expect_pa) begin
      $display("FAIL %s: va=%08h reached %08h, expected %08h", what, va, reached, expect_pa);
      $fatal;
    end
  endtask

  task automatic check_fault(input string       what,
                             input logic [31:0] va,
                             input logic        is_write,
                             input logic        is_fetch);
    logic [31:0] data;
    logic        fault;
    access(va, is_write, is_fetch, data, fault);
    if (!fault) begin
      $display("FAIL %s: expected a page fault on va=%08h", what, va);
      $fatal;
    end
  endtask

  // -------------------------------------------------------------------- scenes
  integer index;
  initial begin
    for (index = 0; index < 16384; index = index + 1) memory[index] = 32'h0000_0000;
    memory[16'h1400] = 32'h0000_1400;  // PAGE_0
    memory[16'h1800] = 32'h0000_1800;  // PAGE_1
    memory[16'h1c00] = 32'h0000_1c00;  // PAGE_2

    // Root table at ROOT_PA.
    memory[16'h0800] = 32'h2000_0c01;  // va 0000_0000-003f_ffff -> leaf table
    memory[16'h0801] = 32'h2000_001f;  // va 0040_0000-007f_ffff -> 4 MiB megapage
    memory[16'h0802] = 32'h2000_041f;  // megapage with a non zero PPN[0]
    memory[16'h0803] = 32'h2000_3005;  // pointer with W set
    memory[16'h0804] = 32'h2000_3411;  // pointer with U set
    memory[16'h0805] = 32'h0000_0000;  // invalid

    // Leaf table at LEAF_PA.
    memory[16'h0c00] = 32'h2000_141f;  // va 0000_0000 -> PAGE_0, U R W X
    memory[16'h0c01] = 32'h2000_1817;  // va 0000_1000 -> PAGE_1, U R W
    memory[16'h0c02] = 32'h2000_1c19;  // va 0000_2000 -> PAGE_2, U X
    memory[16'h0c03] = 32'h2000_200f;  // va 0000_3000 -> not user accessible
    memory[16'h0c04] = 32'h2000_2400;  // va 0000_4000 -> invalid
    memory[16'h0c05] = 32'h2000_2801;  // va 0000_5000 -> pointer at leaf level
    memory[16'h0c06] = 32'h2000_2c05;  // va 0000_6000 -> W with R and X clear

    rst = 1;
    repeat (4) @(negedge clk);
    rst = 0;
    repeat (2) @(negedge clk);

    check_ok("read", 32'h0000_0000, 1'b0, 1'b0, PAGE_0);
    check_ok("read offset", 32'h0000_0008, 1'b0, 1'b0, PAGE_0 | 32'h8);
    check_ok("read second page", 32'h0000_1000, 1'b0, 1'b0, PAGE_1);
    check_ok("store", 32'h0000_0004, 1'b1, 1'b0, PAGE_0 | 32'h4);
    check_ok("fetch", 32'h0000_0000, 1'b0, 1'b1, PAGE_0);
    check_ok("fetch execute only", 32'h0000_2000, 1'b0, 1'b1, PAGE_2);
    // A 4 MiB megapage takes its offset from va[21:0]; bit 22 only selects the
    // root entry, so va 0040_0000 lands at the very base of the megapage.
    check_ok("megapage", 32'h0040_0000, 1'b0, 1'b0, 32'h8000_0000);
    check_ok("megapage offset", 32'h0040_1234, 1'b0, 1'b0, 32'h8000_1234);

    check_fault("no execute", 32'h0000_1000, 1'b0, 1'b1);
    check_fault("no read", 32'h0000_2000, 1'b0, 1'b0);
    check_fault("no write", 32'h0000_2000, 1'b1, 1'b0);
    check_fault("user bit clear", 32'h0000_3000, 1'b0, 1'b0);
    check_fault("invalid leaf", 32'h0000_4000, 1'b0, 1'b0);
    check_fault("pointer at leaf level", 32'h0000_5000, 1'b0, 1'b0);
    check_fault("reserved leaf encoding", 32'h0000_6000, 1'b0, 1'b0);
    check_fault("unused leaf entry", 32'h0000_8000, 1'b0, 1'b0);
    check_fault("misaligned megapage", 32'h0080_0000, 1'b0, 1'b0);
    check_fault("pointer with write", 32'h00c0_0000, 1'b0, 1'b0);
    check_fault("pointer with user", 32'h0100_0000, 1'b0, 1'b0);
    check_fault("invalid root entry", 32'h0140_0000, 1'b0, 1'b0);

    // Machine mode never translates.
    priv = 1;
    check_ok("machine mode bypass", 32'h1234_5678, 1'b0, 1'b0, 32'h1234_5678);
    priv = 0;

    // satp.MODE == 0 never translates either.
    sv32 = 0;
    check_ok("mode zero bypass", 32'h1234_5678, 1'b0, 1'b0, 32'h1234_5678);

    // ... and turning it back on resumes the walk.
    sv32 = 1;
    check_ok("translation resumes", 32'h0000_1000, 1'b0, 1'b0, PAGE_1);

    $display("LAB6 MMU PASS");
    $finish;
  end

  initial begin
    #100ms;
    $display("FAIL: MMU unit test timed out");
    $fatal;
  end
endmodule
