.text
main:

  #-------------------------------------------------------------
  # Store tests: store, then read the whole word back with lw.
  # Byte/half stores must change ONLY their bytes; the rest of
  # the word must stay as it was (that's what the mask is for).
  #
  # Little-endian: byte 0 = bits [7:0], byte 3 = bits [31:24]
  # x5 = base (0x200), x30 = result, x29 = expected, gp = test number
  #-------------------------------------------------------------

 li x5, 0x200

  #---------------- sw ----------------

test_2:                       # sw full word
 li x6, 0x12345678
 sw x6, 0(x5)
 lw x30, 0(x5)
 li x29, 0x12345678
 li gp, 2
 bne x30, x29, fail

  #---------------- sb ----------------
  # word at 0x204 starts as 0xffffffff

test_3:                       # sb byte 0 -> only bits [7:0] change
 li x6, 0xffffffff
 sw x6, 4(x5)
 li x6, 0xaa
 sb x6, 4(x5)
 lw x30, 4(x5)
 li x29, 0xffffffaa
 li gp, 3
 bne x30, x29, fail

test_4:                       # sb byte 3 -> only bits [31:24] change
 li x6, 0x11
 sb x6, 7(x5)
 lw x30, 4(x5)
 li x29, 0x11ffffaa
 li gp, 4
 bne x30, x29, fail

test_5:                       # sb byte 1
 li x6, 0x22
 sb x6, 5(x5)
 lw x30, 4(x5)
 li x29, 0x11ff22aa
 li gp, 5
 bne x30, x29, fail

test_6:                       # sb byte 2, only the LOW byte of the register is stored
 li x6, 0x12345633
 sb x6, 6(x5)
 lw x30, 4(x5)
 li x29, 0x113322aa
 li gp, 6
 bne x30, x29, fail

  #---------------- sh ----------------

test_7:                       # sh lower half (word starts as 0)
 sw x0, 8(x5)
 li x6, 0xbeef
 sh x6, 8(x5)
 lw x30, 8(x5)
 li x29, 0x0000beef
 li gp, 7
 bne x30, x29, fail

test_8:                       # sh upper half, lower half must survive
 li x6, 0xdead
 sh x6, 10(x5)
 lw x30, 8(x5)
 li x29, 0xdeadbeef
 li gp, 8
 bne x30, x29, fail

test_9:                       # sh upper half, only the LOW half of the register is stored
 li x6, 0xffffffff
 sw x6, 12(x5)
 li x6, 0x7777cafe
 sh x6, 14(x5)
 lw x30, 12(x5)
 li x29, 0xcafeffff
 li gp, 9
 bne x30, x29, fail

  #---------------- negative offset ----------------

test_10:                      # sw with negative offset: 0x214 - 4 = 0x210
 addi x7, x5, 0x14
 li x6, 0x0badf00d
 sw x6, -4(x7)
 lw x30, 16(x5)
 li x29, 0x0badf00d
 li gp, 10
 bne x30, x29, fail

pass:
 li a0, 1
 ebreak
fail:
 li a0, 0xdead
 ebreak