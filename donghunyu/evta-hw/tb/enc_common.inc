// Encoder body shared by enc_evta.cc and etri_ref.cc. Each includes it after
// its own hw_spec.h, so the same code fills the structs of that format.
// ENC_PREFIX(name) gives the exported function name.

#include <string.h>

extern "C" size_t ENC_PREFIX(insn_bytes)() { return sizeof(VTAGenericInsn); }
extern "C" size_t ENC_PREFIX(uop_bytes)() { return sizeof(VTAUop); }

extern "C" void ENC_PREFIX(encode)(const NInsn* in, int n, uint32_t uop_base_elem, void* out) {
  VTAGenericInsn* dst = static_cast<VTAGenericInsn*>(out);
  for (int i = 0; i < n; i++) {
    const NInsn& s = in[i];
    union VTAInsn u;
    memset(&u, 0, sizeof(u));
    if (s.op == N_LOAD || s.op == N_STORE) {
      u.mem.opcode = s.op == N_LOAD ? VTA_OPCODE_LOAD : VTA_OPCODE_STORE;
      u.mem.pop_prev_dep = s.pop_prev;
      u.mem.pop_next_dep = s.pop_next;
      u.mem.push_prev_dep = s.push_prev;
      u.mem.push_next_dep = s.push_next;
      // The ETRI runtime writes VTA_MEM_ID_OUT (4) for stores; a 2-bit field
      // (simulator format) keeps 0, which is why sim_driver.cc accepts UOP.
      u.mem.memory_type = s.mem_type;
      u.mem.sram_base = s.sram_base;
      u.mem.dram_base = s.mem_type == N_MEM_UOP ? uop_base_elem + s.dram_base : s.dram_base;
      u.mem.y_size = s.y_size;
      u.mem.x_size = s.x_size;
      u.mem.x_stride = s.x_stride;
      u.mem.y_pad_0 = s.y_pad0;
      u.mem.y_pad_1 = s.y_pad1;
      u.mem.x_pad_0 = s.x_pad0;
      u.mem.x_pad_1 = s.x_pad1;
    } else if (s.op == N_GEMM) {
      u.gemm.opcode = VTA_OPCODE_GEMM;
      u.gemm.pop_prev_dep = s.pop_prev;
      u.gemm.pop_next_dep = s.pop_next;
      u.gemm.push_prev_dep = s.push_prev;
      u.gemm.push_next_dep = s.push_next;
      u.gemm.reset_reg = s.reset;
      u.gemm.uop_bgn = s.uop_bgn;
      u.gemm.uop_end = s.uop_end;
      u.gemm.iter_out = s.iter_out;
      u.gemm.iter_in = s.iter_in;
      u.gemm.dst_factor_out = s.dst_fo;
      u.gemm.dst_factor_in = s.dst_fi;
      u.gemm.src_factor_out = s.src_fo;
      u.gemm.src_factor_in = s.src_fi;
      u.gemm.wgt_factor_out = s.wgt_fo;
      u.gemm.wgt_factor_in = s.wgt_fi;
    } else if (s.op == N_ALU) {
      u.alu.opcode = VTA_OPCODE_ALU;
      u.alu.pop_prev_dep = s.pop_prev;
      u.alu.pop_next_dep = s.pop_next;
      u.alu.push_prev_dep = s.push_prev;
      u.alu.push_next_dep = s.push_next;
      u.alu.reset_reg = 0;
      u.alu.uop_bgn = s.uop_bgn;
      u.alu.uop_end = s.uop_end;
      u.alu.iter_out = s.iter_out;
      u.alu.iter_in = s.iter_in;
      u.alu.dst_factor_out = s.dst_fo;
      u.alu.dst_factor_in = s.dst_fi;
      u.alu.src_factor_out = s.src_fo;
      u.alu.src_factor_in = s.src_fi;
      u.alu.alu_opcode = s.alu_op;
      u.alu.use_imm = s.use_imm;
      u.alu.imm = s.imm;
    } else {
      u.generic.opcode = VTA_OPCODE_FINISH;
      u.generic.pop_prev_dep = s.pop_prev;
      u.generic.pop_next_dep = s.pop_next;
      u.generic.push_prev_dep = s.push_prev;
      u.generic.push_next_dep = s.push_next;
    }
    memcpy(&dst[i], &u, sizeof(VTAGenericInsn));
  }
}

extern "C" void ENC_PREFIX(encode_uops)(const NUop* in, int n, void* out) {
  VTAUop* dst = static_cast<VTAUop*>(out);
  for (int i = 0; i < n; i++) {
    VTAUop u;
    memset(&u, 0, sizeof(u));
    u.dst_idx = in[i].dst;
    u.src_idx = in[i].src;
    u.wgt_idx = in[i].wgt;
    memcpy(&dst[i], &u, sizeof(VTAUop));
  }
}
