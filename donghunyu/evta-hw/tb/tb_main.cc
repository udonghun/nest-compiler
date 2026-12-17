// EVTA HLS C model vs the ETRI NEST-C simulator.
//
// Generates random VTA programs shaped like the ETRI conv kernels
// (load inp/wgt, load uop, load bias, optional reset, GEMMs, ALU ops, store),
// with the dependency tokens the ETRI runtime would set. Each program is
// encoded twice from the same description:
//   - ETRI ZCU102 format (256-bit insn, 64-bit uop) with ETRI's own structs,
//     executed by the HLS model vta() from hls/vta.cc;
//   - ETRI simulator format (128-bit insn, 32-bit uop), executed by
//     sim_driver.cc.
// Both see the same DRAM contents. The stored outputs must match byte for byte.
//
// usage: tb [programs=500] [seed=1]

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <vector>
#include <random>

#include "vta.h"
#include "tb_ir.h"

static_assert(sizeof(insn_T) * 8 == VTA_INS_WIDTH, "ap_uint insn size");
static_assert(sizeof(uop_T) * 8 == VTA_UOP_WIDTH, "ap_uint uop size");
static_assert(sizeof(bus_T) * 8 == VTA_BUS_WIDTH, "ap_uint bus size");

// Region offsets inside one reference DRAM allocation.
static const size_t MEM_BYTES = 16u << 20;
static const size_t OFF_INP = 0x000000, LEN_INP = 0x100000;
static const size_t OFF_WGT = 0x100000, LEN_WGT = 0x400000;
static const size_t OFF_ACC = 0x500000, LEN_ACC = 0x200000;
static const size_t OFF_OUT = 0x700000, LEN_OUT = 0x100000;
static const size_t OFF_UOP_REF = 0x800000;   // 32-bit uops (simulator)
static const size_t OFF_INS_REF = 0x880000;   // 128-bit insns (simulator)
static const size_t OFF_UOP_HW = 0xA80000;    // 64-bit uops (HLS model)
static const size_t MAX_UOPS = 0x80000 / 8;
static const size_t MAX_INSNS = 0x200000 / 16;

struct Stats {
  long programs = 0, insns = 0, gemm = 0, alu = 0, reset = 0, loads = 0, stores = 0;
  long alu_op[5] = {0, 0, 0, 0, 0};
  long out_bytes = 0;
};

class Gen {
 public:
  Gen(uint32_t seed, uint32_t phys, bool use_mul)
      : rng_(seed), phys_(phys), use_mul_(use_mul) {}

  int r(int lo, int hi) { return std::uniform_int_distribution<int>(lo, hi)(rng_); }

  // Builds one program. Returns the number of output bytes used.
  size_t Build(std::vector<NInsn>* prog, std::vector<NUop>* uops, Stats* st) {
    prog->clear();
    uops->clear();
    out_cursor_ = 0;
    int tiles = r(1, 4);
    for (int t = 0; t < tiles; t++) Tile(t, t == tiles - 1, prog, uops, st);
    NInsn fin = Blank(N_FINISH);
    fin.pop_next = 1;  // token from the last store
    prog->push_back(fin);
    return out_cursor_ * VTA_OUT_ELEM_BYTES;
  }

 private:
  NInsn Blank(int op) {
    NInsn n;
    memset(&n, 0, sizeof(n));
    n.op = op;
    n.iter_out = 1;
    n.iter_in = 1;
    return n;
  }

  void Tile(int t, bool last, std::vector<NInsn>* prog, std::vector<NUop>* uops, Stats* st) {
    // ---- load stage: input (with padding) then weights ----
    NInsn li = Blank(N_LOAD);
    li.mem_type = N_MEM_INP;
    li.y_size = r(1, 6);
    li.x_size = r(1, 8);
    li.x_stride = li.x_size + r(0, 4);
    li.x_pad0 = r(0, 2); li.x_pad1 = r(0, 2);
    li.y_pad0 = r(0, 2); li.y_pad1 = r(0, 2);
    int rows_i = (li.x_pad0 + li.x_size + li.x_pad1) * (li.y_pad0 + li.y_size + li.y_pad1);
    int si = r(0, VTA_INP_BUFF_DEPTH - rows_i);
    li.sram_base = si;
    li.dram_base = (phys_ + OFF_INP) / VTA_INP_ELEM_BYTES +
                   r(0, LEN_INP / VTA_INP_ELEM_BYTES - li.y_size * li.x_stride - 1);
    li.pop_next = t > 0;  // wait until the previous tile's compute is done
    prog->push_back(li);

    NInsn lw = Blank(N_LOAD);
    lw.mem_type = N_MEM_WGT;
    lw.y_size = r(1, 2);
    lw.x_size = r(1, 8);
    lw.x_stride = lw.x_size + r(0, 3);
    int rows_w = lw.x_size * lw.y_size;
    int sw = r(0, VTA_WGT_BUFF_DEPTH - rows_w);
    lw.sram_base = sw;
    lw.dram_base = (phys_ + OFF_WGT) / VTA_WGT_ELEM_BYTES +
                   r(0, LEN_WGT / VTA_WGT_ELEM_BYTES - lw.y_size * lw.x_stride - 1);
    lw.push_next = 1;  // l2g
    prog->push_back(lw);
    st->loads += 2;

    // ---- compute stage ----
    // bias / accumulator tile
    NInsn la = Blank(N_LOAD);
    la.mem_type = N_MEM_ACC;
    la.y_size = r(1, 4);
    la.x_size = r(1, 8);
    la.x_stride = la.x_size + r(0, 3);
    la.x_pad0 = r(0, 1); la.x_pad1 = r(0, 1);
    la.y_pad0 = r(0, 1); la.y_pad1 = r(0, 1);
    int R = (la.x_pad0 + la.x_size + la.x_pad1) * (la.y_pad0 + la.y_size + la.y_pad1);
    int A0 = r(0, VTA_ACC_BUFF_DEPTH - R);
    la.sram_base = A0;
    la.dram_base = (phys_ + OFF_ACC) / VTA_ACC_ELEM_BYTES +
                   r(0, LEN_ACC / VTA_ACC_ELEM_BYTES - la.y_size * la.x_stride - 1);

    std::vector<NInsn> body;
    size_t ubase = uops->size();
    int u0 = r(0, 512);  // uop SRAM base for this tile

    auto add_uops_insn = [&](NInsn n, int nu, bool gemm) {
      // pick loop factors whose span stays inside the tiles
      int span_d = (n.iter_out - 1) * n.dst_fo + (n.iter_in - 1) * n.dst_fi;
      int span_s = (n.iter_out - 1) * n.src_fo + (n.iter_in - 1) * n.src_fi;
      int span_w = (n.iter_out - 1) * n.wgt_fo + (n.iter_in - 1) * n.wgt_fi;
      int src_rows = gemm ? rows_i : R;
      int src_base = gemm ? si : A0;
      if (span_d >= R) { n.dst_fo = n.dst_fi = 0; span_d = 0; }
      if (span_s >= src_rows) { n.src_fo = n.src_fi = 0; span_s = 0; }
      if (span_w >= rows_w) { n.wgt_fo = n.wgt_fi = 0; span_w = 0; }
      n.uop_bgn = u0 + (uops->size() - ubase);
      for (int k = 0; k < nu; k++) {
        NUop u;
        u.dst = A0 + r(0, R - 1 - span_d);
        u.src = src_base + r(0, src_rows - 1 - span_s);
        u.wgt = gemm ? sw + r(0, rows_w - 1 - span_w) : 0;
        uops->push_back(u);
      }
      n.uop_end = u0 + (uops->size() - ubase);
      body.push_back(n);
    };

    if (r(0, 9) < 3) {  // reset part of the accumulator before the GEMMs
      NInsn g = Blank(N_GEMM);
      g.reset = 1;
      g.iter_out = r(1, 3); g.iter_in = r(1, 3);
      g.dst_fo = r(0, 2); g.dst_fi = r(0, 2);
      add_uops_insn(g, r(1, 4), true);
      st->reset++;
    }
    int ngemm = r(1, 3);
    for (int k = 0; k < ngemm; k++) {
      NInsn g = Blank(N_GEMM);
      g.iter_out = r(1, 3); g.iter_in = r(1, 3);
      g.dst_fo = r(0, 2); g.dst_fi = r(0, 2);
      g.src_fo = r(0, 2); g.src_fi = r(0, 2);
      g.wgt_fo = r(0, 2); g.wgt_fi = r(0, 2);
      add_uops_insn(g, r(1, 6), true);
      st->gemm++;
    }
    int nalu = r(1, 4);
    for (int k = 0; k < nalu; k++) {
      NInsn a = Blank(N_ALU);
      a.alu_op = r(0, use_mul_ ? 4 : 3);
      a.iter_out = r(1, 3); a.iter_in = r(1, 3);
      a.dst_fo = r(0, 2); a.dst_fi = r(0, 2);
      a.src_fo = r(0, 2); a.src_fi = r(0, 2);
      if (a.alu_op == N_ALU_SHR) {
        // The ETRI runtime only shifts by an immediate. 16..24 checks the
        // full-width shift amount (TVM read it as a signed 5-bit value).
        a.use_imm = 1;
        a.imm = r(-4, 24);
      } else if (a.alu_op == N_ALU_MUL) {
        a.use_imm = r(0, 1);
        a.imm = r(-128, 127);
      } else {
        a.use_imm = r(0, 1);
        a.imm = r(-32768, 32767);
      }
      add_uops_insn(a, r(1, 6), false);
      st->alu++;
      st->alu_op[a.alu_op]++;
    }
    // Final pass over the whole tile (add 0) so every stored row was last
    // written by GEMM/ALU: the HLS store reads the narrow output buffer that
    // those two fill, the simulator truncates the accumulator.
    {
      NInsn a = Blank(N_ALU);
      a.alu_op = N_ALU_ADD;
      a.use_imm = 1;
      a.imm = 0;
      a.iter_out = R;
      a.dst_fo = 1;
      a.src_fo = 1;
      a.uop_bgn = u0 + (uops->size() - ubase);
      NUop u = {(uint32_t)A0, (uint32_t)A0, 0};
      uops->push_back(u);
      a.uop_end = a.uop_bgn + 1;
      a.push_prev = !last;  // g2l: the next tile may overwrite inp/wgt
      a.push_next = 1;      // g2s
      body.push_back(a);
      st->alu++;
    }

    NInsn lu = Blank(N_LOAD);
    lu.mem_type = N_MEM_UOP;
    lu.sram_base = u0;
    lu.dram_base = ubase;  // index into the uop array
    lu.y_size = 1;
    lu.x_size = uops->size() - ubase;
    lu.x_stride = lu.x_size;
    lu.pop_prev = 1;      // l2g
    lu.pop_next = t > 0;  // s2g from the previous tile's store
    prog->push_back(lu);
    prog->push_back(la);
    st->loads += 2;
    for (auto& n : body) prog->push_back(n);

    // ---- store stage ----
    NInsn s = Blank(N_STORE);
    s.mem_type = N_MEM_OUT;
    s.sram_base = A0;
    if (R % 2 == 0 && r(0, 1)) { s.y_size = 2; s.x_size = R / 2; }
    else { s.y_size = 1; s.x_size = R; }
    s.x_stride = s.x_size + r(0, 3);
    s.dram_base = (phys_ + OFF_OUT) / VTA_OUT_ELEM_BYTES + out_cursor_;
    out_cursor_ += s.y_size * s.x_stride + 1;
    s.pop_prev = 1;   // g2s
    s.push_prev = 1;  // s2g
    prog->push_back(s);
    st->stores++;
  }

  std::mt19937 rng_;
  uint32_t phys_;
  bool use_mul_;
  size_t out_cursor_ = 0;
};

static const char* OpName(int op) {
  static const char* n[] = {"LOAD", "STORE", "GEMM", "FINISH", "ALU"};
  return op >= 0 && op <= 4 ? n[op] : "?";
}

static void DumpProgram(FILE* f, const std::vector<NInsn>& p) {
  for (size_t i = 0; i < p.size(); i++) {
    const NInsn& n = p[i];
    fprintf(f, "%3zu %-6s dep[%d%d%d%d] mem=%d sram=%u dram=%u y=%u x=%u st=%u pad=%u%u%u%u "
               "rst=%d uop=[%u,%u) it=%ux%u f=%u,%u/%u,%u/%u,%u alu=%d imm?%d %d\n",
            i, OpName(n.op), n.pop_prev, n.pop_next, n.push_prev, n.push_next, n.mem_type,
            n.sram_base, n.dram_base, n.y_size, n.x_size, n.x_stride, n.y_pad0, n.y_pad1,
            n.x_pad0, n.x_pad1, n.reset, n.uop_bgn, n.uop_end, n.iter_out, n.iter_in,
            n.dst_fo, n.dst_fi, n.src_fo, n.src_fi, n.wgt_fo, n.wgt_fi, n.alu_op,
            n.use_imm, n.imm);
  }
}

int main(int argc, char** argv) {
  int programs = argc > 1 ? atoi(argv[1]) : 500;
  uint32_t seed = argc > 2 ? (uint32_t)atoi(argv[2]) : 1;
  bool use_mul = getenv("TB_MUL") != nullptr;

  printf("config: inp %d x%d, wgt %d, acc %d, uop %d entries; insn %d bit, uop %d bit\n",
         VTA_INP_BUFF_DEPTH, VTA_BATCH * VTA_BLOCK_IN, VTA_WGT_BUFF_DEPTH, VTA_ACC_BUFF_DEPTH,
         VTA_UOP_BUFF_DEPTH, VTA_INS_WIDTH, VTA_UOP_WIDTH);
  printf("format: ETRI zcu102 insn %zu B uop %zu B | simulator insn %zu B uop %zu B\n",
         evta_insn_bytes(), evta_uop_bytes(), ref_insn_bytes(), ref_uop_bytes());
  if (evta_insn_bytes() * 8 != VTA_INS_WIDTH || evta_uop_bytes() * 8 != VTA_UOP_WIDTH) {
    printf("FAIL: ETRI zcu102 struct sizes differ from evta_spec.h\n");
    return 1;
  }

  // Reference DRAM and the HLS model's flat DRAM share physical addresses:
  // flat[phys] mirrors the simulator's page at phys.
  uint8_t* ref = static_cast<uint8_t*>(ref_alloc(MEM_BYTES));
  uint32_t phys = ref_phys(ref);
  size_t flat_bytes = phys + MEM_BYTES;
  uint8_t* flat = static_cast<uint8_t*>(aligned_alloc(4096, (flat_bytes + 4095) & ~4095ul));
  memset(flat, 0, flat_bytes);
  printf("reference DRAM at phys 0x%x, %zu MB\n", phys, MEM_BYTES >> 20);

  std::mt19937 drng(seed ^ 0x5eed);
  for (size_t i = OFF_INP; i < OFF_ACC; i++) ref[i] = (uint8_t)drng();
  int32_t* bias = reinterpret_cast<int32_t*>(ref + OFF_ACC);
  for (size_t i = 0; i < LEN_ACC / 4; i++)
    bias[i] = (int32_t)(drng() % (1u << 21)) - (1 << 20);
  memcpy(flat + phys, ref, OFF_UOP_REF);

  std::vector<NInsn> prog;
  std::vector<NUop> uops;
  std::vector<insn_T> hw_insns;
  Stats st;
  Gen gen(seed, phys, use_mul);
  int failures = 0;

  for (int p = 0; p < programs; p++) {
    size_t out_bytes = gen.Build(&prog, &uops, &st);
    if (uops.size() > MAX_UOPS || prog.size() > MAX_INSNS) {
      printf("FAIL: program %d too large\n", p);
      return 1;
    }
    memset(ref + OFF_OUT, 0, LEN_OUT);
    memset(flat + phys + OFF_OUT, 0, LEN_OUT);

    // simulator
    uint32_t ref_uop_base = (phys + OFF_UOP_REF) / ref_uop_bytes();
    ref_encode_uops(uops.data(), uops.size(), ref + OFF_UOP_REF);
    ref_encode(prog.data(), prog.size(), ref_uop_base, ref + OFF_INS_REF);
    ref_run(phys + OFF_INS_REF, prog.size());

    // HLS model
    uint32_t hw_uop_base = (phys + OFF_UOP_HW) / evta_uop_bytes();
    evta_encode_uops(uops.data(), uops.size(), flat + phys + OFF_UOP_HW);
    hw_insns.resize(prog.size());
    evta_encode(prog.data(), prog.size(), hw_uop_base, hw_insns.data());
    bus_T* bus = reinterpret_cast<bus_T*>(flat);
    vta(prog.size(), hw_insns.data(), reinterpret_cast<uop_T*>(flat), bus, bus, bus, bus);

    st.programs++;
    st.insns += prog.size();
    st.out_bytes += out_bytes;
    if (memcmp(ref + OFF_OUT, flat + phys + OFF_OUT, out_bytes) != 0) {
      size_t i = 0;
      while (ref[OFF_OUT + i] == flat[phys + OFF_OUT + i]) i++;
      printf("MISMATCH program %d (seed %u): first at out byte %zu (row %zu lane %zu): "
             "sim %d, hls %d\n", p, seed, i, i / VTA_OUT_ELEM_BYTES, i % VTA_OUT_ELEM_BYTES,
             (int8_t)ref[OFF_OUT + i], (int8_t)flat[phys + OFF_OUT + i]);
      if (failures == 0) {
        FILE* f = fopen("out/first_mismatch.txt", "w");
        if (f) { DumpProgram(f, prog); fclose(f); }
        DumpProgram(stdout, prog);
      }
      if (++failures >= 10) break;
    }
  }

  printf("programs %ld, insns %ld (load %ld, gemm %ld + reset %ld, alu %ld, store %ld), "
         "output %ld bytes compared\n",
         st.programs, st.insns, st.loads, st.gemm, st.reset, st.alu, st.stores, st.out_bytes);
  printf("alu ops: min %ld, max %ld, add %ld, shr %ld, mul %ld (plus one add-0 pass per tile)\n",
         st.alu_op[0], st.alu_op[1], st.alu_op[2], st.alu_op[3], st.alu_op[4]);
  if (failures) {
    printf("RESULT FAIL: %d programs differ\n", failures);
    return 1;
  }
  printf("RESULT PASS: HLS model matches the ETRI simulator on all %ld programs\n", st.programs);
  return 0;
}
