"""Deterministic RV32I kernels, a label assembler, and an architectural oracle."""
import random


class Program:
    def __init__(self):
        self.ops = []
        self.labels = {}
        self.data = [(i * 13 + 7) & 0xffff for i in range(1024)]

    def emit(self, op, *args):
        self.ops.append((op, *args))

    def label(self, name):
        self.labels[name] = len(self.ops)

    def loop(self, count, reg, body):
        self.emit("addi", reg, 0, count)
        name = f"loop{len(self.ops)}"
        self.label(name)
        body()
        self.emit("addi", reg, reg, -1)
        self.emit("bne", reg, 0, name)

    def encode(self, pc, op, a=0, b=0, c=0):
        # Loads/stores: destination/source, base, byte displacement.
        if op == "end":
            return 0x00100073
        if op in ("add", "sub"):
            return ((op == "sub") << 30) | c << 20 | b << 15 | a << 7 | 0x33
        if op in ("addi", "andi", "slli", "srli", "lw"):
            f = {"addi": 0, "andi": 7, "slli": 1, "srli": 5, "lw": 2}[op]
            return (c & 4095) << 20 | b << 15 | f << 12 | a << 7 | (3 if op == "lw" else 0x13)
        if op in ("sw", "sh", "sb"):
            f = {"sw": 2, "sh": 1, "sb": 0}[op]
            return ((c >> 5) & 127) << 25 | a << 20 | b << 15 | f << 12 | (c & 31) << 7 | 0x23
        f = {"beq": 0, "bne": 1, "bltu": 6}[op]
        off = (self.labels[c] - pc) * 4
        assert -4096 <= off < 4096
        return ((off >> 12) & 1) << 31 | ((off >> 5) & 63) << 25 | b << 20 | a << 15 | f << 12 | ((off >> 1) & 15) << 8 | ((off >> 11) & 1) << 7 | 0x63

    def reference(self):
        words = [self.encode(i, *instr) for i, instr in enumerate(self.ops)]
        initial = b"".join(w.to_bytes(4, "little") for w in self.data)
        mem = bytearray(initial)
        regs = [0]*32
        trace, accesses = [], []
        pc = 0
        while len(trace) < 100000:
            op, *args = self.ops[pc]
            npc, dest, value = pc+1, 0, 0
            if op != "end":
                a, b, c = args
                if op in ("lw", "sw", "sb", "sh"):
                    address = regs[b]+c
                    size = {"sb": 1, "sh": 2}.get(op, 4)
                    assert 0 <= address <= len(mem)-size and address % size == 0
                    accesses.append((address & ~3, int(op != "lw")))
                    if op == "lw":
                        dest, value = a, int.from_bytes(mem[address:address+4], "little")
                    else:
                        mem[address:address+size] = regs[a].to_bytes(4, "little")[:size]
                elif op in ("beq", "bne", "bltu"):
                    if {"beq": regs[a]==regs[b], "bne": regs[a]!=regs[b], "bltu": regs[a]<regs[b]}[op]:
                        npc = self.labels[c]
                else:
                    dest = a
                    if op == "add": value = regs[b]+regs[c]
                    elif op == "sub": value = regs[b]-regs[c]
                    elif op == "addi": value = regs[b]+c
                    elif op == "andi": value = regs[b]&c
                    elif op == "slli": value = regs[b]<<c
                    elif op == "srli": value = regs[b]>>c
                    else: raise ValueError(op)
            if dest: regs[dest] = value & 0xffffffff
            trace.append((pc*4, npc*4, words[pc], dest, regs[dest]))
            if op == "end": return words, initial, mem, trace, accesses
            pc = npc
        raise ValueError("nonterminating reference")


def workloads():
    cases = {}

    def case(name):
        p = Program()
        cases[name] = p
        return p, p.emit

    for words in (64, 256, 384):
        p, e = case(f"A-array{words*4}")
        def passes():
            for op in ("lw", "sw"):
                e("addi", 1, 0, 0)
                def step():
                    e(op, 5, 1, 0)
                    e("add", 10, 10, 5)
                    e("addi", 1, 1, 4)
                p.loop(words, 2, step)
        p.loop(3, 3, passes)

    for lines, sets in ((2, 1), (3, 1), (4, 1), (3, 4)):
        p, e = case(f"B-{lines}lines-{sets}sets")
        def conflicts():
            for line in range(lines):
                for s in range(sets):
                    e("lw", 5, 0, 512*line+16*s)
                    e("add", 10, 10, 5)
        p.loop(32, 1, conflicts)

    for n in (8, 24, 32):
        for column in (False, True):
            p, e = case(f"C-{'col' if column else 'row'}{n}")
            def outer():
                e("add", 2, 1, 0)
                def inner():
                    e("lw", 5, 2, 0); e("add", 10, 10, 5)
                    e("addi", 2, 2, 4*n if column else 4)
                p.loop(n, 3, inner)
                e("addi", 1, 1, 4 if column else 4*n)
            p.loop(n, 4, outer)

    p, e = case("C-matmul4")
    p.data[:32] = [1+i%4 for i in range(32)]
    # C[i,j] = sum A[i,k]*B[k,j]; RV32I has no MUL.
    for i in range(4):
        for j in range(4):
            e("addi", 10, 0, 0)
            for k in range(4):
                e("lw", 1, 0, 4*(4*i+k)); e("lw", 2, 0, 64+4*(4*k+j))
                lab = f"mul{i}{j}{k}"
                p.label(lab); e("add", 10, 10, 1); e("addi", 2, 2, -1); e("bne", 2, 0, lab)
            e("sw", 10, 0, 128+4*(4*i+j))

    p, e = case("D-random")
    def random_step():
        # Full-period LCG modulo 512, seed 0.
        e("slli", 2, 1, 2); e("add", 1, 1, 2); e("addi", 1, 1, 73)
        e("andi", 1, 1, 511); e("slli", 2, 1, 2); e("lw", 5, 2, 0); e("add", 10, 10, 5)
    p.loop(512, 3, random_step)

    for binary in (False, True):
        p, e = case("D-binary" if binary else "D-linear")
        p.data[:128] = range(128)
        for j, key in enumerate((91, 23, 127, 60, 2, 75)):
            e("addi", 3, 0, key)
            e("addi", 1, 0, 0); e("addi", 2, 0, 128)
            lab, found = f"search{j}", f"found{j}"
            p.label(lab)
            if binary:
                e("add", 4, 1, 2); e("srli", 4, 4, 1)
            else:
                e("add", 4, 1, 0)
            e("slli", 5, 4, 2); e("lw", 6, 5, 0); e("beq", 6, 3, found)
            if binary:
                e("bltu", 6, 3, f"up{j}"); e("add", 2, 4, 0); e("beq", 0, 0, lab)
                p.label(f"up{j}")
            e("addi", 1, 4, 1); e("bne", 1, 2, lab)
            p.label(found); e("add", 10, 10, 4)

    p, e = case("D-chase")
    order = list(range(512))
    random.Random(552).shuffle(order)
    for i, w in enumerate(order): p.data[w] = 4*order[(i+1)%512]
    p.loop(600, 2, lambda: e("lw", 1, 1, 0))

    p, e = case("D-sort")
    p.data[:16] = range(16, 0, -1)
    e("addi", 1, 0, 15)
    p.label("pass"); e("addi", 2, 0, 0); e("add", 3, 1, 0)
    p.label("pair"); e("lw", 5, 2, 0); e("lw", 6, 2, 4); e("bltu", 5, 6, "sorted")
    e("sw", 6, 2, 0); e("sw", 5, 2, 4)
    p.label("sorted"); e("addi", 2, 2, 4); e("addi", 3, 3, -1); e("bne", 3, 0, "pair")
    e("addi", 1, 1, -1); e("bne", 1, 0, "pass")

    for mode in ("hits", "cold", "mixed", "burst-read"):
        p, e = case(f"E-{mode}")
        e("addi", 5, 0, 37)
        def stores():
            for i in range(12):
                if mode == "mixed":
                    e(("sb","sh","sw")[i%3], 5, 0, 4*i+(1 if i%3==0 else 0))
                    e("lw", 6, 0, 4*i)
                elif mode == "cold":
                    e("sw", 5, 1, 16*i)
                else:
                    e("sw", 5, 0, 4*(i%4))
            if mode == "cold": e("addi", 1, 1, 192)
            if mode == "burst-read":
                e("lw", 6, 2, 256); e("addi", 2, 2, 16)
        p.loop(20 if mode=="cold" else 32, 3, stores)

    for consumer in ("load","alu","branch","store"):
        for gap in (False, True):
            p, e = case(f"F-{consumer}-{'gap' if gap else 'adj'}")
            p.data[0] = 16
            def dependency():
                e("lw", 5, 0, 0)
                if gap: e("addi", 9, 9, 1)
                if consumer=="load": e("lw", 6, 5, 0)
                if consumer=="alu": e("add", 10, 10, 5)
                if consumer=="branch":
                    e("beq", 5, 0, "done")
                if consumer=="store": e("sw", 5, 0, 32)
                if not gap: e("addi", 9, 9, 1)
            p.loop(96, 3, dependency)
            p.label("done")
    for p in cases.values(): p.emit("end")
    return cases
