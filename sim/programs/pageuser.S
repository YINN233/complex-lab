  # Ver.3 paging acceptance program.
  #
  # The monitor writes this image to the physical address 0x80100000 and runs
  # it with "G 0x0", so every address in here is a virtual address:
  #
  #   va 0x00000000  -> pa 0x80100000   user code
  #   va 0x7FC10000  -> pa 0x80400000   user data
  #   va 0x7FFFFFF0  -> pa 0x807EFFF0   user stack (sp starts at 0x80000000)
  #
  # Success leaves 0x5A5A5A5A and 0x00001234 in the first two user data words,
  # 1 in the third one, and 0x0BADF00D on the stack. A mismatch stores 0x0DEAD
  # in the third word instead, so the testbench can tell the two apart.

  .option norvc
  .option norelax

  .section .text
  .globl _start
_start:
  lui   t0, 0x7FC10          # t0 = 0x7FC10000, the user data window
  li    t1, 0x5A5A5A5A
  sw    t1, 0(t0)            # pa 0x80400000 <- 0x5A5A5A5A
  li    t2, 0x00001234
  sw    t2, 8(t0)            # pa 0x80400008 <- 0x00001234

  lw    t3, 0(t0)            # read both words back through the MMU
  bne   t3, t1, fail
  lw    t4, 8(t0)
  bne   t4, t2, fail

  addi  sp, sp, -16          # sp starts at 0x80000000
  li    t5, 0x0BADF00D
  sw    t5, 0(sp)            # va 0x7FFFFFF0 -> pa 0x807EFFF0
  lw    t6, 0(sp)
  bne   t6, t5, fail
  addi  sp, sp, 16

  li    t1, 1
  sw    t1, 4(t0)            # pa 0x80400004 <- 1: everything worked
  jr    ra                   # back to the monitor trampoline

fail:
  li    t1, 0x0000DEAD
  sw    t1, 4(t0)            # pa 0x80400004 <- 0xDEAD: something failed
  jr    ra
