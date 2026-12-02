  # Ver.3 page fault program, also linked at virtual address 0.
  #
  # Each block reaches the unmapped virtual address 0x30000000 so the MMU has
  # to raise a page fault: cause 15 for the store, 13 for the load and 12 for
  # the instruction fetch. For the store and the load mtval holds the offending
  # virtual address and mepc the PC of the faulting access; for the fetch both
  # hold the address that could not be translated. The monitor has no page
  # fault handler, so it reports mepc, mcause and mtval through its fatal path
  # and reboots.
  #
  # The *_AT symbols exist only so the testbench can predict mepc.

  .option norvc
  .option norelax

  .section .text
  .globl _start
_start:
  .globl PAGE_STORE
PAGE_STORE:
  lui   t0, 0x30000          # va 0x30000000 is not mapped
  li    t1, 1
  .globl PAGE_STORE_AT
PAGE_STORE_AT:
  sw    t1, 0(t0)            # store page fault
1:
  j     1b

  .globl PAGE_LOAD
PAGE_LOAD:
  lui   t0, 0x30000
  .globl PAGE_LOAD_AT
PAGE_LOAD_AT:
  lw    t1, 0(t0)            # load page fault
1:
  j     1b

  .globl PAGE_FETCH
PAGE_FETCH:
  lui   t0, 0x30000
  .globl PAGE_FETCH_AT
PAGE_FETCH_AT:
  jalr  zero, 0(t0)          # instruction page fault at va 0x30000000
1:
  j     1b
