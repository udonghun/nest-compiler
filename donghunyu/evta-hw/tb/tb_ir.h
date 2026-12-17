// Format-neutral VTA program description shared by the testbench pieces.
// enc_evta.cc turns it into the ETRI ZCU102 format (256-bit insn, 64-bit uop),
// etri_ref.cc into the ETRI simulator format (128-bit insn, 32-bit uop).
#ifndef TB_IR_H_
#define TB_IR_H_

#include <stdint.h>
#include <stddef.h>

enum { N_LOAD = 0, N_STORE = 1, N_GEMM = 2, N_FINISH = 3, N_ALU = 4 };
enum { N_MEM_UOP = 0, N_MEM_WGT = 1, N_MEM_INP = 2, N_MEM_ACC = 3, N_MEM_OUT = 4 };
enum { N_ALU_MIN = 0, N_ALU_MAX = 1, N_ALU_ADD = 2, N_ALU_SHR = 3, N_ALU_MUL = 4 };

struct NInsn {
  int op;
  int pop_prev, pop_next, push_prev, push_next;
  // load / store
  int mem_type;
  uint32_t sram_base;
  uint32_t dram_base;  // element index; for UOP loads an index into the uop array
  uint32_t y_size, x_size, x_stride;
  uint32_t y_pad0, y_pad1, x_pad0, x_pad1;
  // gemm / alu
  int reset;
  uint32_t uop_bgn, uop_end, iter_out, iter_in;
  uint32_t dst_fo, dst_fi, src_fo, src_fi, wgt_fo, wgt_fi;
  int alu_op, use_imm;
  int32_t imm;
};

struct NUop {
  uint32_t dst, src, wgt;
};

// enc_evta.cc (built against ETRI include/zcu102/vta/hw_spec.h)
extern "C" size_t evta_insn_bytes();
extern "C" size_t evta_uop_bytes();
extern "C" void evta_encode(const NInsn* in, int n, uint32_t uop_base_elem, void* out);
extern "C" void evta_encode_uops(const NUop* in, int n, void* out);

// etri_ref.cc (built against ETRI include/simulator + lib/simulator)
extern "C" size_t ref_insn_bytes();
extern "C" size_t ref_uop_bytes();
extern "C" void ref_encode(const NInsn* in, int n, uint32_t uop_base_elem, void* out);
extern "C" void ref_encode_uops(const NUop* in, int n, void* out);
extern "C" void* ref_alloc(size_t bytes);
extern "C" uint32_t ref_phys(void* virt);
extern "C" void ref_run(uint32_t insn_phys, uint32_t count);

#endif  // TB_IR_H_
