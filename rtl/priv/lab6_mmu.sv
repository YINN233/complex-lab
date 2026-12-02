`timescale 1ns / 1ps

`default_nettype none

// Sv32 page table walker, the MMU of monitor Ver.3.
//
// The walker sits between the CPU's Wishbone arbiter and the physical bus:
//
//   arbiter --(virtual address)--> lab6_mmu --(physical address)--> timer / wb_mux_3
//
// It reads the virtual address of a fetch or of a load/store, walks the page
// table with two extra physical reads, checks the leaf permissions, and then
// issues the real physical access.
//
// It answers the requesting master with an error instead of data when the walk
// fails (a page fault, cause 12/13/15) and also when the physical bus itself
// refuses the access (an access fault, cause 1/5/7). wb_page_fault_o tells the
// two apart.
//
// When translation does not apply (satp.MODE == 0, or the hart runs in M mode)
// the module is a combinational pass-through, so the base monitor keeps exactly
// the bus timing it had before the MMU existed. A physical error still travels
// back, as an acknowledgement carrying the error, so that an unmapped address
// raises a precise exception instead of hanging the bus forever.
//
// Simplifications the course documentation explicitly allows:
//   * the 34 bit physical address keeps its low 32 bits;
//   * RSW, D, A and G are ignored; the monitor presets A and D on every leaf;
//   * there is no TLB, so SFENCE.VMA is a no-op and no flush port is needed.
module lab6_mmu (
    input  wire        clk_i,
    input  wire        rst_i,

    // Translation control, driven by the CSR file in lab6_trap.
    input  wire        sv32_i,        // satp.MODE == 1
    input  wire        priv_i,        // 1 = M mode, 0 = U mode
    input  wire [21:0] satp_ppn_i,    // satp.PPN, the root page table number

    // Request side: the Wishbone arbiter, carrying a virtual address.
    input  wire        wb_cyc_i,
    input  wire        wb_stb_i,
    input  wire        wb_we_i,
    input  wire [31:0] wb_adr_i,
    input  wire [31:0] wb_dat_i,
    input  wire [3:0]  wb_sel_i,
    input  wire        fetch_i,       // 1 = instruction fetch, 0 = load/store
    output logic        wb_ack_o,
    output logic        wb_err_o,      // page fault or access fault
    output logic        wb_page_fault_o,  // the error above is a page fault
    output logic [31:0] wb_dat_o,

    // Physical side: the address decoder and the peripherals.
    output logic        phy_cyc_o,
    output logic        phy_stb_o,
    output logic        phy_we_o,
    output logic [31:0] phy_adr_o,
    output logic [31:0] phy_dat_o,
    output logic [3:0]  phy_sel_o,
    input  wire        phy_ack_i,
    input  wire        phy_err_i,     // the physical bus refused the access
    input  wire [31:0] phy_dat_i
);

  localparam logic [1:0] ST_IDLE = 2'd0, ST_TXN = 2'd1, ST_RESP = 2'd2;
  localparam logic [1:0] LV_ROOT = 2'd0, LV_LEAF = 2'd1, LV_DATA = 2'd2;

  logic        active, walk_mode;
  logic [1:0]  state, level;

  // Latched request.
  logic [31:0] va, store_data;
  logic [ 3:0] store_sel;
  logic        store_we, is_fetch;

  // Walk state.
  logic [31:0] root_pte, leaf_pte, phys_addr, load_data;
  logic [19:0] root_ppn;
  logic [31:0] phy_adr_mux;
  logic        walk_fault, bus_fault;

  assign active = sv32_i && !priv_i;
  // Once a walk starts it must be carried to the end even if the hart leaves
  // U mode in the middle of it (a trap during a fetch translation, for
  // instance), otherwise the walker would never see its acknowledgement.
  assign walk_mode = active || (state != ST_IDLE);

  // ------------------------------------------------------------- PTE decoding
  // Privileged spec 4.3.2. An entry with R=0 and X=0 points at the next level;
  // W is reserved in that case. D, A and U say nothing about a pointer: they are
  // only meaningful in a leaf, so they must not be looked at here. A supervisor
  // whose root entries carry U = 1 (or D/A) is still perfectly valid, and
  // rejecting it would fault on every single access.
  function automatic logic pte_leaf(input logic [31:0] pte);
    // A leaf must have R or X set. Privileged spec 4.3.2 additionally makes the
    // encoding R=0 with W=1 reserved, so such an entry is neither a valid leaf
    // nor a valid pointer and faults at either level.
    pte_leaf = pte[0] && (pte[1] || pte[3]) && !(pte[2] && !pte[1]);
  endfunction

  function automatic logic pte_pointer_ok(input logic [31:0] pte);
    pte_pointer_ok = pte[0] && !pte[1] && !pte[2] && !pte[3];
  endfunction

  // Translation only runs in U mode, so every reachable leaf must have U set.
  function automatic logic leaf_allowed(input logic [31:0] pte,
                                        input logic        we,
                                        input logic        fetch);
    logic ok;
    begin
      ok = pte[4];
      if (fetch) ok = ok && pte[3];
      else if (we) ok = ok && pte[2];
      else ok = ok && pte[1];
      leaf_allowed = ok;
    end
  endfunction

  // A level 1 leaf is a 4 MiB megapage, which must be 4 MiB aligned.
  function automatic logic megapage_aligned(input logic [31:0] pte);
    megapage_aligned = (pte[19:10] == 10'b0);
  endfunction

  // --------------------------------------------------------- downstream address
  always_comb begin
    unique case (level)
      LV_ROOT: phy_adr_mux = {satp_ppn_i[19:0], va[31:22], 2'b00};
      LV_LEAF: phy_adr_mux = {root_ppn, va[21:12], 2'b00};
      default: phy_adr_mux = phys_addr;
    endcase
  end

  // The walker drives the physical bus while a translation is in flight, and
  // passes the request through untouched otherwise.
  assign phy_cyc_o = walk_mode ? (state == ST_TXN) : wb_cyc_i;
  assign phy_stb_o = walk_mode ? ((state == ST_TXN) && !phy_ack_i) : wb_stb_i;
  assign phy_we_o  = walk_mode ? ((state == ST_TXN) && (level == LV_DATA) && store_we)
                               : wb_we_i;
  assign phy_adr_o = walk_mode ? phy_adr_mux : wb_adr_i;
  assign phy_dat_o = walk_mode ? ((level == LV_DATA) ? store_data : 32'b0) : wb_dat_i;
  assign phy_sel_o = walk_mode ? ((level == LV_DATA) ? store_sel : 4'b1111) : wb_sel_i;

  // A refused physical access is acknowledged with an error so that the master
  // upstream completes its handshake and can raise a precise exception.
  assign wb_ack_o  = walk_mode ? (state == ST_RESP) : (phy_ack_i || phy_err_i);
  assign wb_dat_o  = walk_mode ? ((walk_fault || bus_fault) ? 32'b0 : load_data)
                               : phy_dat_i;
  assign wb_err_o  = walk_mode ? ((state == ST_RESP) && (walk_fault || bus_fault))
                               : phy_err_i;
  assign wb_page_fault_o = walk_mode && (state == ST_RESP) && walk_fault;

  // ------------------------------------------------------------------ the walk
  always_ff @(posedge clk_i) begin
    if (rst_i) begin
      state <= ST_IDLE;
      level <= LV_ROOT;
      va <= '0;
      store_data <= '0;
      store_sel <= 4'b1111;
      store_we <= 1'b0;
      is_fetch <= 1'b0;
      root_pte <= '0;
      leaf_pte <= '0;
      root_ppn <= '0;
      phys_addr <= '0;
      load_data <= '0;
      walk_fault <= 1'b0;
      bus_fault <= 1'b0;
    end else begin
      case (state)
        ST_IDLE: begin
          walk_fault <= 1'b0;
          bus_fault <= 1'b0;
          if (active && wb_cyc_i && wb_stb_i) begin
            va <= wb_adr_i;
            store_data <= wb_dat_i;
            store_sel <= wb_sel_i;
            store_we <= wb_we_i;
            is_fetch <= fetch_i;
            level <= LV_ROOT;
            state <= ST_TXN;
          end
        end

        ST_TXN: begin
          if (phy_err_i) begin
            // The physical bus refused one of the walk's own reads or the final
            // access. The walk never validated a leaf, so this is an access
            // fault (cause 1/5/7), not a page fault.
            bus_fault <= 1'b1;
            state <= ST_RESP;
          end else if (phy_ack_i) begin
            unique case (level)
              LV_ROOT: begin
                root_pte <= phy_dat_i;
                if (pte_leaf(phy_dat_i)) begin
                  if (megapage_aligned(phy_dat_i) &&
                      leaf_allowed(phy_dat_i, store_we, is_fetch)) begin
                    // 4 MiB megapage: the low 22 bits of the address come from va.
                    phys_addr <= {phy_dat_i[29:20], va[21:0]};
                    level <= LV_DATA;
                  end else begin
                    walk_fault <= 1'b1;
                    state <= ST_RESP;
                  end
                end else if (pte_pointer_ok(phy_dat_i)) begin
                  root_ppn <= phy_dat_i[29:10];
                  level <= LV_LEAF;
                end else begin
                  walk_fault <= 1'b1;
                  state <= ST_RESP;
                end
              end

              LV_LEAF: begin
                leaf_pte <= phy_dat_i;
                if (pte_leaf(phy_dat_i) &&
                    leaf_allowed(phy_dat_i, store_we, is_fetch)) begin
                  phys_addr <= {phy_dat_i[29:10], va[11:0]};
                  level <= LV_DATA;
                end else begin
                  walk_fault <= 1'b1;
                  state <= ST_RESP;
                end
              end

              default: begin  // LV_DATA: the physical access finished
                load_data <= phy_dat_i;
                state <= ST_RESP;
              end
            endcase
          end
        end

        default: state <= ST_IDLE;  // ST_RESP acknowledges for one cycle
      endcase
    end
  end
endmodule

`default_nettype wire
