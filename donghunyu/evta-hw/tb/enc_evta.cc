// Encodes test programs with the ETRI runtime's own ZCU102 structs
// (vta_lib include/zcu102/vta/hw_spec.h). The HLS model decodes these bytes
// with evta_spec.h, so a layout difference between the two shows up as a
// mismatch. Built with -I <vta_lib>/include/zcu102/vta and the -D VTA_LOG_*
// values of the bitstream under test.
#include "hw_spec.h"
#include "tb_ir.h"

#define ENC_PREFIX(name) evta_##name
#include "enc_common.inc"
