#!/usr/bin/env python3
"""Tiny RV32I assembler + random structured program generator.

Used only for the B_v1 prefetch regression (tb/run_pf_regress.sh). It emits
byte-per-line little-endian hex files in the same format as tb/program.mem.

usage: pf_gen.py <out.mem> <seed> <kind> [words]
  kind: mix    random blocks, forward/backward branches, calls, loops
        loops  tight nested loops (backward branches, strong counters)
        far    many strongly-taken forward jumps over cold padding
        calls  repeated calls through jal/jalr to far functions
        branchy data-dependent (xorshift) forward branches in a long loop:
                mispredictions, BTB thrash, wrong-path prefetch candidates
"""
import random
import sys


def r_type(f7, rs2, rs1, f3, rd, op):
    return (f7 << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12) | (rd << 7) | op


def i_type(imm, rs1, f3, rd, op):
    return ((imm & 0xFFF) << 20) | (rs1 << 15) | (f3 << 12) | (rd << 7) | op


def s_type(imm, rs2, rs1, f3, op):
    return (((imm >> 5) & 0x7F) << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12) | ((imm & 0x1F) << 7) | op


def b_type(imm, rs2, rs1, f3):
    return (((imm >> 12) & 1) << 31) | (((imm >> 5) & 0x3F) << 25) | (rs2 << 20) | (rs1 << 15) | \
           (f3 << 12) | (((imm >> 1) & 0xF) << 8) | (((imm >> 11) & 1) << 7) | 0x63


def j_type(imm, rd):
    return (((imm >> 20) & 1) << 31) | (((imm >> 1) & 0x3FF) << 21) | (((imm >> 11) & 1) << 20) | \
           (((imm >> 12) & 0xFF) << 12) | (rd << 7) | 0x6F


class Asm:
    def __init__(self):
        self.items = []  # (kind, payload)
        self.labels = {}

    def label(self, name):
        self.items.append(("label", name))

    def emit(self, word):
        self.items.append(("word", word & 0xFFFFFFFF))

    def addi(self, rd, rs1, imm):
        self.emit(i_type(imm, rs1, 0, rd, 0x13))

    def alu(self, f3, f7, rd, rs1, rs2):
        self.emit(r_type(f7, rs2, rs1, f3, rd, 0x33))

    def alui(self, f3, rd, rs1, imm):
        self.emit(i_type(imm, rs1, f3, rd, 0x13))

    def lui(self, rd, imm20):
        self.emit(((imm20 & 0xFFFFF) << 12) | (rd << 7) | 0x37)

    def lw(self, rd, rs1, imm):
        self.emit(i_type(imm, rs1, 2, rd, 0x03))

    def sw(self, rs2, rs1, imm):
        self.emit(s_type(imm, rs2, rs1, 2, 0x23))

    def jalr(self, rd, rs1, imm):
        self.emit(i_type(imm, rs1, 0, rd, 0x67))

    def branch(self, f3, rs1, rs2, target):
        self.items.append(("branch", (f3, rs1, rs2, target)))

    def jal(self, rd, target):
        self.items.append(("jal", (rd, target)))

    def nop(self):
        self.addi(0, 0, 0)

    def ebreak(self):
        self.emit(0x00100073)

    def here(self):
        return sum(1 for k, _ in self.items if k != "label")

    def assemble(self):
        pc = 0
        for k, p in self.items:
            if k == "label":
                self.labels[p] = pc
            else:
                pc += 4
        out = []
        pc = 0
        for k, p in self.items:
            if k == "label":
                continue
            if k == "word":
                out.append(p)
            elif k == "branch":
                f3, rs1, rs2, t = p
                out.append(b_type(self.labels[t] - pc, rs2, rs1, f3))
            elif k == "jal":
                rd, t = p
                out.append(j_type(self.labels[t] - pc, rd))
            pc += 4
        return out


BEQ, BNE, BLT, BGE = 0, 1, 4, 5
ADD, SLL, XOR, OR, AND = (0, 0), (1, 0), (4, 0), (6, 0), (7, 0)


def rand_alu(a, rng, regs):
    rd, rs1, rs2 = rng.choice(regs), rng.choice(regs + [0]), rng.choice(regs + [0])
    k = rng.randrange(6)
    if k == 0:
        a.alu(0, 0, rd, rs1, rs2)
    elif k == 1:
        a.alu(0, 0x20, rd, rs1, rs2)
    elif k == 2:
        a.alu(4, 0, rd, rs1, rs2)
    elif k == 3:
        a.alu(6, 0, rd, rs1, rs2)
    elif k == 4:
        a.alui(0, rd, rs1, rng.randrange(-100, 100))
    else:
        a.alui(7, rd, rs1, rng.randrange(0, 255))


def gen_mix(rng, nwords):
    a = Asm()
    data = 0x1000 - 0x400  # data pointer (dmem addresses) in x31
    regs = [5, 6, 7, 8, 9, 10, 11, 12]
    a.addi(31, 0, 0x200)
    for r in regs:
        a.addi(r, 0, rng.randrange(1, 50))
    nfun = 4
    uid = [0]

    def lab(p):
        uid[0] += 1
        return "%s%d" % (p, uid[0])

    # main body: random structured blocks
    while a.here() < nwords - 60 - nfun * 12:
        k = rng.randrange(8)
        if k <= 2:
            for _ in range(rng.randrange(2, 9)):
                rand_alu(a, rng, regs)
        elif k == 3:  # forward if
            l = lab("skip")
            a.branch(rng.choice([BEQ, BNE, BLT, BGE]), rng.choice(regs), rng.choice(regs), l)
            for _ in range(rng.randrange(1, 12)):
                rand_alu(a, rng, regs)
            a.label(l)
        elif k == 4:  # counted loop
            l = lab("loop")
            cnt = rng.choice([20, 21, 22])
            a.addi(cnt, 0, rng.randrange(3, 12))
            a.label(l)
            for _ in range(rng.randrange(2, 10)):
                rand_alu(a, rng, [r for r in regs])
            a.addi(cnt, cnt, -1)
            a.branch(BNE, cnt, 0, l)
        elif k == 5:  # call
            a.jal(1, "fun%d" % rng.randrange(nfun))
        elif k == 6:  # jump over cold padding
            l = lab("over")
            a.jal(0, l)
            for _ in range(rng.randrange(1, 20)):
                a.emit(rng.getrandbits(32) & 0xFFFFFF00 | 0x13)  # junk that would be legal-ish but never executed
            a.label(l)
        else:  # memory
            off = rng.randrange(0, 32) * 4
            a.sw(rng.choice(regs), 31, off)
            a.lw(rng.choice(regs), 31, off)
    a.ebreak()
    for f in range(nfun):
        a.label("fun%d" % f)
        for _ in range(rng.randrange(3, 10)):
            rand_alu(a, rng, regs)
        a.jalr(0, 1, 0)
    return a.assemble()


def gen_loops(rng, nwords):
    a = Asm()
    a.addi(5, 0, 0)
    a.addi(20, 0, 30)
    a.label("outer")
    a.addi(21, 0, 9)
    a.label("inner")
    for _ in range(rng.randrange(4, 18)):
        rand_alu(a, rng, [6, 7, 8, 9])
    a.addi(5, 5, 1)
    a.addi(21, 21, -1)
    a.branch(BNE, 21, 0, "inner")
    for _ in range(rng.randrange(2, 20)):
        rand_alu(a, rng, [6, 7, 8, 9])
    a.addi(20, 20, -1)
    a.branch(BNE, 20, 0, "outer")
    a.ebreak()
    return a.assemble()


def gen_far(rng, nwords):
    a = Asm()
    a.addi(5, 0, 0)
    n = 0
    a.addi(20, 0, 6)
    a.label("top")
    nseg = max(4, (nwords - 20) // 22)
    for s in range(nseg):
        for _ in range(rng.randrange(1, 5)):
            rand_alu(a, rng, [6, 7, 8, 9])
        a.addi(5, 5, 1)
        a.jal(0, "seg%d" % (s + 1))
        for _ in range(rng.randrange(4, 17)):
            a.nop()
        a.label("seg%d" % (s + 1))
    a.addi(20, 20, -1)
    a.branch(BNE, 20, 0, "top")
    a.ebreak()
    return a.assemble()


def gen_calls(rng, nwords):
    a = Asm()
    a.addi(20, 0, 25)
    a.label("top")
    nf = 6
    for f in range(nf):
        a.jal(1, "f%d" % f)
        rand_alu(a, rng, [6, 7, 8])
    a.addi(20, 20, -1)
    a.branch(BNE, 20, 0, "top")
    a.ebreak()
    for f in range(nf):
        for _ in range(rng.randrange(20, 60)):
            a.nop() if rng.random() < 0.3 else rand_alu(a, rng, [6, 7, 8, 9])
        a.label("f%d" % f)
        for _ in range(rng.randrange(3, 9)):
            rand_alu(a, rng, [6, 7, 8, 9])
        a.jalr(0, 1, 0)
    return a.assemble()


def gen_branchy(rng, nwords):
    a = Asm()
    a.addi(5, 0, rng.randrange(1, 2000))     # xorshift state
    a.addi(20, 0, 40)                        # outer iterations
    a.label("top")
    nblk = max(8, (nwords - 12) // 14)
    for b in range(nblk):
        a.alui(1, 6, 5, 13)                  # x6 = x5 << 13
        a.alu(4, 0, 5, 5, 6)                 # x5 ^= x6
        a.alui(5, 6, 5, 17)                  # x6 = x5 >> 17
        a.alu(4, 0, 5, 5, 6)                 # x5 ^= x6
        a.alui(1, 6, 5, 5)
        a.alu(4, 0, 5, 5, 6)
        a.alui(7, 7, 5, 1 << rng.randrange(0, 4))   # x7 = x5 & bit
        l = "b%d" % b
        k = rng.randrange(4)
        if k == 0:
            a.jal(0, l)                      # unconditional jump over cold words
            for _ in range(rng.randrange(1, 10)):
                a.nop()
        else:
            a.branch(rng.choice([BEQ, BNE]), 7, 0, l)
            for _ in range(rng.randrange(1, 7)):
                rand_alu(a, rng, [8, 9, 10, 11])
        a.label(l)
        a.addi(8, 8, 1)
    a.addi(20, 20, -1)
    a.branch(BNE, 20, 0, "top")
    a.ebreak()
    return a.assemble()


def main():
    out, seed, kind = sys.argv[1], int(sys.argv[2]), sys.argv[3]
    nwords = int(sys.argv[4]) if len(sys.argv) > 4 else 600
    rng = random.Random(seed)
    words = {"mix": gen_mix, "loops": gen_loops, "far": gen_far, "calls": gen_calls, "branchy": gen_branchy}[kind](rng, nwords)
    with open(out, "w") as f:
        for w in words:  # byte-per-line, little endian (same layout as program.mem)
            for b in range(4):
                f.write("%02x\n" % ((w >> (8 * b)) & 0xFF))


if __name__ == "__main__":
    main()
