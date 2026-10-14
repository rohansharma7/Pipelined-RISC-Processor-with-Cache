.text
main:

  #-------------------------------------------------------------
  # sub (register - register)
  #   x30 = result, x29 = expected, gp = test number
  #-------------------------------------------------------------

test_2:                       # 0 - 0
 li x1, 0x00000000
 li x2, 0x00000000
 sub x30, x1, x2
 li x29, 0x00000000
 li gp, 2
 bne x30, x29, fail

test_3:                       # 1 - 1
 li x1, 0x00000001
 li x2, 0x00000001
 sub x30, x1, x2
 li x29, 0x00000000
 li gp, 3
 bne x30, x29, fail

test_4:                       # 3 - 7 = -4
 li x1, 0x00000003
 li x2, 0x00000007
 sub x30, x1, x2
 li x29, 0xfffffffc
 li gp, 4
 bne x30, x29, fail

test_5:                       # 0 - (-32768) = 32768
 li x1, 0x00000000
 li x2, 0xffff8000
 sub x30, x1, x2
 li x29, 0x00008000
 li gp, 5
 bne x30, x29, fail

test_6:                       # most negative - 0
 li x1, 0x80000000
 li x2, 0x00000000
 sub x30, x1, x2
 li x29, 0x80000000
 li gp, 6
 bne x30, x29, fail

test_7:                       # most negative - (-32768)
 li x1, 0x80000000
 li x2, 0xffff8000
 sub x30, x1, x2
 li x29, 0x80008000
 li gp, 7
 bne x30, x29, fail

test_8:                       # 0 - 0x7fff
 li x1, 0x00000000
 li x2, 0x00007fff
 sub x30, x1, x2
 li x29, 0xffff8001
 li gp, 8
 bne x30, x29, fail

test_9:                       # most positive - 0
 li x1, 0x7fffffff
 li x2, 0x00000000
 sub x30, x1, x2
 li x29, 0x7fffffff
 li gp, 9
 bne x30, x29, fail

test_10:                      # most negative - positive: wraps to positive
 li x1, 0x80000000
 li x2, 0x00007fff
 sub x30, x1, x2
 li x29, 0x7fff8001
 li gp, 10
 bne x30, x29, fail

test_11:                      # most positive - negative: wraps to negative
 li x1, 0x7fffffff
 li x2, 0xffff8000
 sub x30, x1, x2
 li x29, 0x80007fff
 li gp, 11
 bne x30, x29, fail

test_12:                      # 0 - (-1) = 1
 li x1, 0x00000000
 li x2, 0xffffffff
 sub x30, x1, x2
 li x29, 0x00000001
 li gp, 12
 bne x30, x29, fail

test_13:                      # -1 - 1 = -2
 li x1, 0xffffffff
 li x2, 0x00000001
 sub x30, x1, x2
 li x29, 0xfffffffe
 li gp, 13
 bne x30, x29, fail

test_14:                      # -1 - (-1) = 0
 li x1, 0xffffffff
 li x2, 0xffffffff
 sub x30, x1, x2
 li x29, 0x00000000
 li gp, 14
 bne x30, x29, fail

  #-------------------------------------------------------------
  # sub source/destination tests
  #-------------------------------------------------------------

test_15:                      # rd = rs1
 li x1, 13
 li x2, 11
 sub x1, x1, x2
 li x29, 2
 li gp, 15
 bne x1, x29, fail

test_16:                      # rd = rs2
 li x1, 14
 li x2, 11
 sub x2, x1, x2
 li x29, 3
 li gp, 16
 bne x2, x29, fail

test_17:                      # rd = rs1 = rs2
 li x1, 13
 sub x1, x1, x1
 li x29, 0
 li gp, 17
 bne x1, x29, fail

test_18:                      # rs1 = x0
 li x2, 15
 sub x1, x0, x2
 li x29, -15
 li gp, 18
 bne x1, x29, fail

test_19:                      # rs2 = x0
 li x1, 32
 sub x2, x1, x0
 li x29, 32
 li gp, 19
 bne x2, x29, fail

test_20:                      # rd = x0 (write must be ignored)
 li x1, 16
 li x2, 30
 sub x0, x1, x2
 li x29, 0
 li gp, 20
 bne x0, x29, fail

  #-------------------------------------------------------------
  # "subtract immediate": RV32I has no subi, so it's addi with a
  # negative immediate
  #-------------------------------------------------------------

test_21:                      # 5 + (-3) = 2
 li x1, 5
 addi x30, x1, -3
 li x29, 2
 li gp, 21
 bne x30, x29, fail

test_22:                      # 10 + (-10) = 0
 li x1, 10
 addi x30, x1, -10
 li x29, 0
 li gp, 22
 bne x30, x29, fail

test_23:                      # 0 + (-1) = -1
 li x1, 0
 addi x30, x1, -1
 li x29, 0xffffffff
 li gp, 23
 bne x30, x29, fail

test_24:                      # most negative + (-1): wraps to most positive
 li x1, 0x80000000
 addi x30, x1, -1
 li x29, 0x7fffffff
 li gp, 24
 bne x30, x29, fail

test_25:                      # largest negative immediate
 li x1, 0
 addi x30, x1, -2048
 li x29, 0xfffff800
 li gp, 25
 bne x30, x29, fail

pass:
 li a0, 1
 ebreak
fail:
 li a0, 0xdead
 ebreak