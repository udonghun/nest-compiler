// Board driver replacement: the ETRI ZCU102 runtime (vta_lib lib/zcu102/api.cc,
// include/zcu102/cmd_queue.h) talks to the device only through these
// functions of include/zcu102/vta/driver.h. Here "physical memory" is one
// mmap'ed arena (phys = offset in it) and VTADeviceRun executes the
// instruction stream on the HLS C model instead of the FPGA.
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>

#include "vta.h"  // hls/: insn_T, uop_T, bus_T, vta()

typedef uint32_t vta_phy_addr_t;
typedef void* VTADeviceHandle;

static const size_t ARENA_BYTES = 1ul << 30;  // phys addresses stay 32-bit
static uint8_t* g_arena = nullptr;
static size_t g_next = 0x1000;  // phys 0 is never handed out

// Instruction statistics, read by resnet_main.cc.
extern "C" {
uint64_t fake_runs = 0, fake_insns = 0, fake_gemm = 0, fake_alu = 0, fake_load = 0,
         fake_store = 0;
}

static uint8_t* Arena() {
  if (!g_arena) {
    void* p = mmap(nullptr, ARENA_BYTES, PROT_READ | PROT_WRITE,
                   MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
    if (p == MAP_FAILED) { perror("mmap"); abort(); }
    g_arena = static_cast<uint8_t*>(p);
  }
  return g_arena;
}

extern "C" {  // driver.h is a C interface

void* VTAMemAlloc(size_t size, int cached) {
  uint8_t* a = Arena();
  size_t at = g_next;
  g_next = (g_next + size + 0xfff) & ~size_t(0xfff);
  if (g_next > ARENA_BYTES) { fprintf(stderr, "fake_driver: arena full\n"); abort(); }
  memset(a + at, 0, size);
  return a + at;
}

void VTAMemFree(void* buf) {}  // bump allocator; one process per run

vta_phy_addr_t VTAMemGetPhyAddr(void* buf) {
  return static_cast<vta_phy_addr_t>(static_cast<uint8_t*>(buf) - Arena());
}

void VTAMemCopyFromHost(void* dst, const void* src, size_t size) { memcpy(dst, src, size); }
void VTAMemCopyToHost(void* dst, const void* src, size_t size) { memcpy(dst, src, size); }
void VTAFlushCache(void* vir_addr, vta_phy_addr_t phy_addr, int size) {}
void VTAInvalidateCache(void* vir_addr, vta_phy_addr_t phy_addr, int size) {}

VTADeviceHandle VTADeviceAlloc(int index) { return reinterpret_cast<VTADeviceHandle>(1 + index); }
void VTADeviceFree(VTADeviceHandle handle) {}

int VTADeviceRun(VTADeviceHandle device, vta_phy_addr_t insn_phy_addr, uint32_t insn_count,
                 uint32_t wait_cycles) {
  uint8_t* a = Arena();
  insn_T* insns = reinterpret_cast<insn_T*>(a + insn_phy_addr);
  for (uint32_t i = 0; i < insn_count; i++) {
    VTAGenericInsn g;
    memcpy(&g, &insns[i], sizeof(g));
    if (g.opcode == VTA_OPCODE_GEMM) fake_gemm++;
    else if (g.opcode == VTA_OPCODE_ALU) fake_alu++;
    else if (g.opcode == VTA_OPCODE_LOAD) fake_load++;
    else if (g.opcode == VTA_OPCODE_STORE) fake_store++;
  }
  fake_runs++;
  fake_insns += insn_count;
  bus_T* bus = reinterpret_cast<bus_T*>(a);
  vta(insn_count, insns, reinterpret_cast<uop_T*>(a), bus, bus, bus, bus);
  return 0;
}

}  // extern "C"
