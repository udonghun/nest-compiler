/*
 * EVTA hardware spec for the ZCU102 port.
 *
 * Derived from Apache TVM vta-hw include/vta/hw_spec.h (Apache License 2.0).
 * Changed to the instruction and micro-op formats that the ETRI NEST-C
 * runtime (vta_lib include/zcu102) emits for the ZCU102 EVTA bitstreams:
 *   - instructions are 256 bits (TVM: 128). The fields are the same; padding
 *     fills the rest. GEMM carries an extra gemm_from_output bit.
 *   - micro-ops are 64-bit containers (TVM: 32). Same fields.
 *   - memory id is 3 bits (adds OUT=4, MOVE=5), opcode adds XP_GEMM=5,
 *     ALU opcode is 3 bits and adds MUL=4.
 *   - ALU src_factor and the uop src field use the INP buffer depth width
 *     (TVM: ACC). In the configurations below both are the same width.
 *
 * Every parameter can be overridden with -D. The defaults are the ETRI
 * 4-core bitstream zcu102_4_1x16_i8w8a32_16_15_18_17.
 */

#ifndef EVTA_SPEC_H_
#define EVTA_SPEC_H_

#ifdef __cplusplus
extern "C" {
#endif

#include <stdint.h>

/* ---- configuration (ETRI vta_lib CMakeLists.txt, zcu102) ---- */
#ifndef VTA_LOG_INP_WIDTH
#define VTA_LOG_INP_WIDTH 3
#endif
#ifndef VTA_LOG_WGT_WIDTH
#define VTA_LOG_WGT_WIDTH 3
#endif
#ifndef VTA_LOG_ACC_WIDTH
#define VTA_LOG_ACC_WIDTH 5
#endif
#ifndef VTA_LOG_OUT_WIDTH
#define VTA_LOG_OUT_WIDTH 3
#endif
#ifndef VTA_LOG_BATCH
#define VTA_LOG_BATCH 0
#endif
#ifndef VTA_LOG_BLOCK_IN
#define VTA_LOG_BLOCK_IN 4
#endif
#ifndef VTA_LOG_BLOCK_OUT
#define VTA_LOG_BLOCK_OUT 4
#endif
#ifndef VTA_LOG_UOP_BUFF_SIZE
#define VTA_LOG_UOP_BUFF_SIZE 16
#endif
#ifndef VTA_LOG_INP_BUFF_SIZE
#define VTA_LOG_INP_BUFF_SIZE 15
#endif
#ifndef VTA_LOG_WGT_BUFF_SIZE
#define VTA_LOG_WGT_BUFF_SIZE 18
#endif
#ifndef VTA_LOG_ACC_BUFF_SIZE
#define VTA_LOG_ACC_BUFF_SIZE 17
#endif
#ifndef VTA_LOG_BUS_WIDTH
#define VTA_LOG_BUS_WIDTH 7
#endif

/* AXI-lite register offsets the ETRI runtime writes (same as TVM). */
#ifndef VTA_FETCH_INSN_COUNT_OFFSET
#define VTA_FETCH_INSN_COUNT_OFFSET 16
#endif
#ifndef VTA_FETCH_INSN_ADDR_OFFSET
#define VTA_FETCH_INSN_ADDR_OFFSET 24
#endif
#ifndef VTA_LOAD_INP_ADDR_OFFSET
#define VTA_LOAD_INP_ADDR_OFFSET 16
#endif
#ifndef VTA_LOAD_WGT_ADDR_OFFSET
#define VTA_LOAD_WGT_ADDR_OFFSET 24
#endif
#ifndef VTA_COMPUTE_DONE_WR_OFFSET
#define VTA_COMPUTE_DONE_WR_OFFSET 16
#endif
#ifndef VTA_COMPUTE_DONE_RD_OFFSET
#define VTA_COMPUTE_DONE_RD_OFFSET 24
#endif
#ifndef VTA_COMPUTE_UOP_ADDR_OFFSET
#define VTA_COMPUTE_UOP_ADDR_OFFSET 32
#endif
#ifndef VTA_COMPUTE_BIAS_ADDR_OFFSET
#define VTA_COMPUTE_BIAS_ADDR_OFFSET 40
#endif
#ifndef VTA_STORE_OUT_ADDR_OFFSET
#define VTA_STORE_OUT_ADDR_OFFSET 16
#endif

/* ---- derived sizes ---- */
#define VTA_BUS_WIDTH (1 << VTA_LOG_BUS_WIDTH)
#define VTA_LOG_INS_WIDTH 8
#define VTA_INS_WIDTH (1 << VTA_LOG_INS_WIDTH)
#define VTA_LOG_UOP_WIDTH 6
#define VTA_UOP_WIDTH (1 << VTA_LOG_UOP_WIDTH)
#define VTA_WGT_WIDTH (1 << VTA_LOG_WGT_WIDTH)
#define VTA_INP_WIDTH (1 << VTA_LOG_INP_WIDTH)
#define VTA_OUT_WIDTH (1 << VTA_LOG_OUT_WIDTH)
#define VTA_ACC_WIDTH (1 << VTA_LOG_ACC_WIDTH)
#define VTA_BATCH (1 << VTA_LOG_BATCH)
#define VTA_BLOCK_IN (1 << VTA_LOG_BLOCK_IN)
#define VTA_BLOCK_OUT (1 << VTA_LOG_BLOCK_OUT)

#define VTA_UOP_BUFF_SIZE (1 << VTA_LOG_UOP_BUFF_SIZE)
#define VTA_WGT_BUFF_SIZE (1 << VTA_LOG_WGT_BUFF_SIZE)
#define VTA_INP_BUFF_SIZE (1 << VTA_LOG_INP_BUFF_SIZE)
#define VTA_ACC_BUFF_SIZE (1 << VTA_LOG_ACC_BUFF_SIZE)

#define VTA_INP_MATRIX_WIDTH (VTA_INP_WIDTH * VTA_BATCH * VTA_BLOCK_IN)
#define VTA_WGT_MATRIX_WIDTH (VTA_WGT_WIDTH * VTA_BLOCK_OUT * VTA_BLOCK_IN)
#define VTA_ACC_MATRIX_WIDTH (VTA_ACC_WIDTH * VTA_BATCH * VTA_BLOCK_OUT)
#define VTA_OUT_MATRIX_WIDTH (VTA_OUT_WIDTH * VTA_BATCH * VTA_BLOCK_OUT)

#define INP_MAT_AXI_RATIO (VTA_INP_MATRIX_WIDTH / VTA_BUS_WIDTH)
#define WGT_MAT_AXI_RATIO (VTA_WGT_MATRIX_WIDTH / VTA_BUS_WIDTH)
#define ACC_MAT_AXI_RATIO (VTA_ACC_MATRIX_WIDTH / VTA_BUS_WIDTH)
#define OUT_MAT_AXI_RATIO (VTA_OUT_MATRIX_WIDTH / VTA_BUS_WIDTH)

#define VTA_INS_ELEM_BYTES (VTA_INS_WIDTH / 8)
#define VTA_UOP_ELEM_BYTES (VTA_UOP_WIDTH / 8)
#define VTA_INP_ELEM_BYTES (VTA_INP_MATRIX_WIDTH / 8)
#define VTA_WGT_ELEM_BYTES (VTA_WGT_MATRIX_WIDTH / 8)
#define VTA_ACC_ELEM_BYTES (VTA_ACC_MATRIX_WIDTH / 8)
#define VTA_OUT_ELEM_BYTES (VTA_OUT_MATRIX_WIDTH / 8)

#define VTA_UOP_BUFF_DEPTH (VTA_UOP_BUFF_SIZE / VTA_UOP_ELEM_BYTES)
#define VTA_LOG_UOP_BUFF_DEPTH (VTA_LOG_UOP_BUFF_SIZE - VTA_LOG_UOP_WIDTH + 3)
#define VTA_WGT_BUFF_DEPTH (VTA_WGT_BUFF_SIZE / VTA_WGT_ELEM_BYTES)
#define VTA_LOG_WGT_BUFF_DEPTH \
  (VTA_LOG_WGT_BUFF_SIZE - VTA_LOG_BLOCK_OUT - VTA_LOG_BLOCK_IN - VTA_LOG_WGT_WIDTH + 3)
#define VTA_INP_BUFF_DEPTH (VTA_INP_BUFF_SIZE / VTA_INP_ELEM_BYTES)
#define VTA_LOG_INP_BUFF_DEPTH \
  (VTA_LOG_INP_BUFF_SIZE - VTA_LOG_BATCH - VTA_LOG_BLOCK_IN - VTA_LOG_INP_WIDTH + 3)
#define VTA_ACC_BUFF_DEPTH (VTA_ACC_BUFF_SIZE / VTA_ACC_ELEM_BYTES)
#define VTA_LOG_ACC_BUFF_DEPTH \
  (VTA_LOG_ACC_BUFF_SIZE - VTA_LOG_BATCH - VTA_LOG_BLOCK_OUT - VTA_LOG_ACC_WIDTH + 3)

/* ---- encodings ---- */
#define VTA_OPCODE_BIT_WIDTH 3
#define VTA_ALU_OPCODE_BIT_WIDTH 3

#define VTA_OPCODE_LOAD 0
#define VTA_OPCODE_STORE 1
#define VTA_OPCODE_GEMM 2
#define VTA_OPCODE_FINISH 3
#define VTA_OPCODE_ALU 4
#define VTA_OPCODE_XP_GEMM 5   /* ETRI BNN path, not implemented here */

#define VTA_ALU_OPCODE_MIN 0
#define VTA_ALU_OPCODE_MAX 1
#define VTA_ALU_OPCODE_ADD 2
#define VTA_ALU_OPCODE_SHR 3
#define VTA_ALU_OPCODE_MUL 4

#define VTA_MEMOP_ID_BIT_WIDTH 3
#define VTA_MEMOP_SRAM_ADDR_BIT_WIDTH 16
#define VTA_MEMOP_DRAM_ADDR_BIT_WIDTH 32
#define VTA_MEMOP_SIZE_BIT_WIDTH 16
#define VTA_MEMOP_STRIDE_BIT_WIDTH 16
#define VTA_MEMOP_PAD_BIT_WIDTH 4
#define VTA_MEMOP_PAD_VAL_BIT_WIDTH 2
#define VTA_LOOP_ITER_WIDTH 14
#define VTA_ALUOP_IMM_BIT_WIDTH 16
#define VTA_SHR_ARG_BIT_WIDTH (VTA_LOG_ACC_WIDTH)
#define VTA_MUL_ARG_BIT_WIDTH 8

#define VTA_MEM_ID_UOP 0
#define VTA_MEM_ID_WGT 1
#define VTA_MEM_ID_INP 2
#define VTA_MEM_ID_ACC 3
#define VTA_MEM_ID_OUT 4
#define VTA_MEM_ID_MOVE 5      /* ETRI BNN path, not implemented here */

/* micro-op field positions inside the 64-bit container */
#define VTA_UOP_GEM_0_0 0
#define VTA_UOP_GEM_0_1 (VTA_UOP_GEM_0_0 + VTA_LOG_ACC_BUFF_DEPTH - 1)
#define VTA_UOP_GEM_1_0 (VTA_UOP_GEM_0_1 + 1)
#define VTA_UOP_GEM_1_1 (VTA_UOP_GEM_1_0 + VTA_LOG_INP_BUFF_DEPTH - 1)
#define VTA_UOP_GEM_2_0 (VTA_UOP_GEM_1_1 + 1)
#define VTA_UOP_GEM_2_1 (VTA_UOP_GEM_2_0 + VTA_LOG_WGT_BUFF_DEPTH - 1)
#define VTA_UOP_ALU_0_0 0
#define VTA_UOP_ALU_0_1 (VTA_UOP_ALU_0_0 + VTA_LOG_ACC_BUFF_DEPTH - 1)
#define VTA_UOP_ALU_1_0 (VTA_UOP_ALU_0_1 + 1)
#define VTA_UOP_ALU_1_1 (VTA_UOP_ALU_1_0 + VTA_LOG_INP_BUFF_DEPTH - 1)

/* ---- instruction formats (256 bits each) ---- */
typedef struct {
  uint64_t opcode         : VTA_OPCODE_BIT_WIDTH;
  uint64_t pop_prev_dep   : 1;
  uint64_t pop_next_dep   : 1;
  uint64_t push_prev_dep  : 1;
  uint64_t push_next_dep  : 1;
  uint64_t pad_0          : 64 - VTA_OPCODE_BIT_WIDTH - 4;
  uint64_t pad_1          : 64;
  uint64_t pad_2          : 64;
  uint64_t pad_3          : 64;
} VTAGenericInsn;

typedef struct {
  uint64_t opcode         : VTA_OPCODE_BIT_WIDTH;
  uint64_t pop_prev_dep   : 1;
  uint64_t pop_next_dep   : 1;
  uint64_t push_prev_dep  : 1;
  uint64_t push_next_dep  : 1;
  uint64_t memory_type    : VTA_MEMOP_ID_BIT_WIDTH;
  uint64_t sram_base      : VTA_MEMOP_SRAM_ADDR_BIT_WIDTH;
  uint64_t dram_base      : VTA_MEMOP_DRAM_ADDR_BIT_WIDTH;
  uint64_t y_size         : VTA_MEMOP_SIZE_BIT_WIDTH;
  uint64_t x_size         : VTA_MEMOP_SIZE_BIT_WIDTH;
  uint64_t x_stride       : VTA_MEMOP_STRIDE_BIT_WIDTH;
  uint64_t y_pad_0        : VTA_MEMOP_PAD_BIT_WIDTH;
  uint64_t y_pad_1        : VTA_MEMOP_PAD_BIT_WIDTH;
  uint64_t x_pad_0        : VTA_MEMOP_PAD_BIT_WIDTH;
  uint64_t x_pad_1        : VTA_MEMOP_PAD_BIT_WIDTH;
  uint64_t pad_0          : 32;
  uint64_t pad_1          : 64;
} VTAMemInsn;

typedef struct {
  uint64_t opcode         : VTA_OPCODE_BIT_WIDTH;
  uint64_t pop_prev_dep   : 1;
  uint64_t pop_next_dep   : 1;
  uint64_t push_prev_dep  : 1;
  uint64_t push_next_dep  : 1;
  uint64_t reset_reg      : 1;
  uint64_t uop_bgn        : VTA_LOG_UOP_BUFF_DEPTH;
  uint64_t uop_end        : VTA_LOG_UOP_BUFF_DEPTH + 1;
  uint64_t iter_out       : VTA_LOOP_ITER_WIDTH;
  uint64_t iter_in        : VTA_LOOP_ITER_WIDTH;
  uint64_t dst_factor_out : VTA_LOG_ACC_BUFF_DEPTH;
  uint64_t dst_factor_in  : VTA_LOG_ACC_BUFF_DEPTH;
  uint64_t src_factor_out : VTA_LOG_INP_BUFF_DEPTH;
  uint64_t src_factor_in  : VTA_LOG_INP_BUFF_DEPTH;
  uint64_t wgt_factor_out : VTA_LOG_WGT_BUFF_DEPTH;
  uint64_t wgt_factor_in  : VTA_LOG_WGT_BUFF_DEPTH;
  uint64_t gemm_from_output : 1;   /* the ETRI runtime always writes 0 */
  uint64_t pad_0          : 32;
  uint64_t pad_1          : 64;
} VTAGemInsn;

typedef struct {
  uint64_t opcode         : VTA_OPCODE_BIT_WIDTH;
  uint64_t pop_prev_dep   : 1;
  uint64_t pop_next_dep   : 1;
  uint64_t push_prev_dep  : 1;
  uint64_t push_next_dep  : 1;
  uint64_t reset_reg      : 1;
  uint64_t uop_bgn        : VTA_LOG_UOP_BUFF_DEPTH;
  uint64_t uop_end        : VTA_LOG_UOP_BUFF_DEPTH + 1;
  uint64_t iter_out       : VTA_LOOP_ITER_WIDTH;
  uint64_t iter_in        : VTA_LOOP_ITER_WIDTH;
  uint64_t dst_factor_out : VTA_LOG_ACC_BUFF_DEPTH;
  uint64_t dst_factor_in  : VTA_LOG_ACC_BUFF_DEPTH;
  uint64_t src_factor_out : VTA_LOG_INP_BUFF_DEPTH;
  uint64_t src_factor_in  : VTA_LOG_INP_BUFF_DEPTH;
  uint64_t alu_opcode     : VTA_ALU_OPCODE_BIT_WIDTH;
  uint64_t use_imm        : 1;
  int64_t  imm            : VTA_ALUOP_IMM_BIT_WIDTH;
  uint64_t pad_0          : 32;
  uint64_t pad_1          : 64;
} VTAAluInsn;

union VTAInsn {
  VTAGenericInsn generic;
  VTAMemInsn mem;
  VTAGemInsn gemm;
  VTAAluInsn alu;
};

typedef struct {
  uint64_t dst_idx    : VTA_LOG_ACC_BUFF_DEPTH;
  uint64_t src_idx    : VTA_LOG_INP_BUFF_DEPTH;
  uint64_t wgt_idx    : VTA_LOG_WGT_BUFF_DEPTH;
} VTAUop;

#ifdef __cplusplus
}
#endif

#endif  /* EVTA_SPEC_H_ */
