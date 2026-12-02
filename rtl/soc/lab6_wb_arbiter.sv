`timescale 1ns / 1ps

module lab6_wb_arbiter (
    input  logic        clk_i, rst_i,
    input  logic        if_cyc_i, if_stb_i,
    input  logic [31:0] if_addr_i,
    output logic        if_ack_o,
    output logic [31:0] if_rdata_o,
    input  logic        mem_cyc_i, mem_stb_i, mem_we_i,
    input  logic [31:0] mem_addr_i, mem_wdata_i,
    input  logic [3:0]  mem_sel_i,
    output logic        mem_ack_o,
    output logic [31:0] mem_rdata_o,
    output logic        bus_cyc_o, bus_stb_o, bus_we_o,
    output logic [31:0] bus_addr_o, bus_wdata_o,
    output logic [3:0]  bus_sel_o,
    input  logic        bus_ack_i,
    input  logic        bus_err_i,
    input  logic        bus_page_fault_i,
    input  logic [31:0] bus_rdata_i,
    output logic        bus_fetch_o,
    output logic        if_err_o,
    output logic        mem_err_o,
    output logic        if_page_fault_o,
    output logic        mem_page_fault_o
);
  typedef enum logic [1:0] {IDLE, FETCH, DATA} owner_t;
  owner_t owner, selected;

  always_comb begin
    selected = owner;
    if (owner == IDLE) begin
      if (mem_cyc_i) selected = DATA;
      else if (if_cyc_i) selected = FETCH;
    end
  end

  always_ff @(posedge clk_i) begin
    if (rst_i || !bus_cyc_o || bus_ack_i) owner <= IDLE;
    else owner <= selected;
  end

  assign bus_cyc_o = !rst_i && ((selected == DATA && mem_cyc_i) ||
                               (selected == FETCH && if_cyc_i));
  assign bus_stb_o = bus_cyc_o && ((selected == DATA) ? mem_stb_i : if_stb_i);
  assign bus_we_o = (selected == DATA) && mem_we_i;
  assign bus_addr_o = (selected == DATA) ? mem_addr_i : if_addr_i;
  assign bus_wdata_o = (selected == DATA) ? mem_wdata_i : 32'b0;
  assign bus_sel_o = (selected == DATA) ? mem_sel_i : 4'b1111;
  assign mem_ack_o = bus_cyc_o && (selected == DATA) && bus_ack_i;
  assign if_ack_o = bus_cyc_o && (selected == FETCH) && bus_ack_i;
  assign mem_rdata_o = bus_rdata_i;
  assign if_rdata_o = bus_rdata_i;

  // The MMU needs to know whether the selected master fetches instructions.
  assign bus_fetch_o = (selected == FETCH);

  // A bus error is reported to whoever owns the transfer, one cycle later so
  // that it lines up with the registered handshake of wb_master (wb_ack_i in
  // cycle X, resp_valid_o in cycle X+1). The companion bit says which kind of
  // error it was: a page fault (cause 12/13/15) or an access fault (1/5/7).
  logic if_err_reg, mem_err_reg, if_page_reg, mem_page_reg;
  always_ff @(posedge clk_i) begin
    if (rst_i) begin
      if_err_reg <= 1'b0;
      mem_err_reg <= 1'b0;
      if_page_reg <= 1'b0;
      mem_page_reg <= 1'b0;
    end else begin
      if_err_reg <= bus_cyc_o && (selected == FETCH) && bus_err_i;
      mem_err_reg <= bus_cyc_o && (selected == DATA) && bus_err_i;
      if_page_reg <= bus_cyc_o && (selected == FETCH) && bus_err_i &&
                     bus_page_fault_i;
      mem_page_reg <= bus_cyc_o && (selected == DATA) && bus_err_i &&
                      bus_page_fault_i;
    end
  end
  assign if_err_o = if_err_reg;
  assign mem_err_o = mem_err_reg;
  assign if_page_fault_o = if_page_reg;
  assign mem_page_fault_o = mem_page_reg;
endmodule
