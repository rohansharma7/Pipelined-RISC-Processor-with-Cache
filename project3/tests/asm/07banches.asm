.text
main:

  #-------------------------------------------------------------
  # Branch tests
  #   "taken" tests:     branch must jump over the `jal x0, fail`
  #   "not taken" tests: branch targets fail, so it must NOT jump
  #   gp holds the current test number (check it if a0 = 0xdead)
  #-------------------------------------------------------------

  #---------------- beq ----------------
T2:  li gp, 2                 # beq taken (equal)
     li x1, 5
     li x2, 5
     beq x1, x2, T3
     jal x0, fail

T3:  li gp, 3                 # beq not taken (different)
     li x1, 5
     li x2, 6
     beq x1, x2, fail

  #---------------- bne ----------------
T4:  li gp, 4                 # bne taken (different)
     li x1, 0
     li x2, 1
     bne x1, x2, T5
     jal x0, fail

T5:  li gp, 5                 # bne not taken (equal)
     li x1, 7
     li x2, 7
     bne x1, x2, fail

 #---------------- blt (signed) ----------------
T6:  li gp, 6                 # blt taken: -1 < 0
     li x1, -1
     li x2, 0
     blt x1, x2, T7
     jal x0, fail

T7:  li gp, 7                 # blt not taken: 0 < -1 is false
     li x1, 0
     li x2, -1
     blt x1, x2, fail

T8:  li gp, 8                 # blt not taken: equal
     li x1, 3
     li x2, 3
     blt x1, x2, fail

 #---------------- bge (signed) ----------------
T9:  li gp, 9                 # bge taken: 0 >= -1
     li x1, 0
     li x2, -1
     bge x1, x2, T10
     jal x0, fail

T10: li gp, 10                # bge taken: equal
     li x1, 3
     li x2, 3
     bge x1, x2, T11
     jal x0, fail

T11: li gp, 11                # bge not taken: -1 >= 0 is false
     li x1, -1
     li x2, 0
     bge x1, x2, fail

  #---------------- bltu (unsigned) ----------------
T12: li gp, 12                # bltu taken: 0 < 0xffffffff
     li x1, 0
     li x2, 0xffffffff
     bltu x1, x2, T13
     jal x0, fail

T13: li gp, 13                
     li x1, 0xffffffff        
     li x2, 0
     bltu x1, x2, fail

T14: li gp, 14                # bltu not taken: equal
     li x1, 9
     li x2, 9
     bltu x1, x2, fail

 #---------------- bgeu (unsigned) ----------------
T15: li gp, 15               
     li x1, 0xffffffff
     li x2, 0
     bgeu x1, x2, T16
     jal x0, fail

T16: li gp, 16                # bgeu taken: equal
     li x1, 9
     li x2, 9
     bgeu x1, x2, T17
     jal x0, fail

T17: li gp, 17               
     li x1, 0
     li x2, 0xffffffff
     bgeu x1, x2, fail

pass:
     li a0, 1
     ebreak
fail:
     li a0, 0xdead
     ebreak