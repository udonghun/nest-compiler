// Reference side: the ETRI NEST-C behavioural simulator
// (vta_lib lib/simulator/sim_driver.cc), in its own 128-bit / 32-bit format.
// Built with -I <vta_lib>/include/simulator and linked with sim_driver.cc,
// sim_tlpp.cc and virtual_memory.cc. Those sources are not in this repo;
// ci/synth.sh copies them from the server's nestc-upstream checkout.
#include "hw_spec.h"
#include "driver.h"
#include "tb_ir.h"

#define ENC_PREFIX(name) ref_##name
#include "enc_common.inc"

static VTADeviceHandle g_dev = nullptr;

extern "C" void* ref_alloc(size_t bytes) {
  void* p = VTAMemAlloc(bytes, 0);
  memset(p, 0, bytes);
  return p;
}

extern "C" uint32_t ref_phys(void* virt) {
  return static_cast<uint32_t>(VTAMemGetPhyAddr(virt));
}

extern "C" void ref_run(uint32_t insn_phys, uint32_t count) {
  if (!g_dev) g_dev = VTADeviceAlloc(0);
  VTADeviceRun(g_dev, insn_phys, count, 0);
}
