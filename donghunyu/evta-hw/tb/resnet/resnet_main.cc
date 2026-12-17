// Runs the ResNet-18 convolution layers through the ETRI NEST-C conv kernel
// (vta_lib lib/Bundle/VTABundle.cpp convolution_wo_tr) with the tile
// schedules the compiler uses (include/Backends/VTA/VTASchedules.h).
//
// The same source is built twice (tb/resnet/build.sh):
//   board: ETRI ZCU102 runtime (256-bit insns) + fake_driver.cc -> HLS C model
//   sim:   ETRI simulator runtime (lib/simulator) -> sim_driver.cc
// Inputs are deterministic, so the two output directories must be identical.
//
// usage: resnet <out dir> [layer index]
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <string>
#include <vector>
#include <random>
#include <chrono>
#include <set>

#if NESTC_USE_VTASIM
#include "simulator/vta/runtime.h"
#else
#include "zcu102/vta/runtime.h"
#endif
#include "Bundle/VTABundle.h"

#if !NESTC_USE_VTASIM
extern "C" uint64_t fake_runs, fake_insns, fake_gemm, fake_alu, fake_load, fake_store;
#endif

struct Layer {
  const char* name;
  int H, W, C, KN, K, stride, pad;
  int nvt, tile_h, tile_w;  // VTASchedules.h (untuned: 1, 14, 14)
  bool relu;
};

// ResNet-18 convolutions on VTA. Shapes and schedules as NEST-C compiles them.
// conv1 (7x7, C=3) is not here: VTASave.cpp sends a conv to VTA only when the
// input channels are a multiple of 16, so conv1 runs on the CPU.
static const Layer kLayers[] = {
    {"l1_3x3", 56, 56, 64, 64, 3, 1, 1, 2, 8, 56, true},
    {"l2_down_1x1", 56, 56, 64, 128, 1, 2, 0, 2, 7, 28, false},
    {"l2_3x3_s2", 56, 56, 64, 128, 3, 2, 1, 2, 8, 28, true},
    {"l2_3x3", 28, 28, 128, 128, 3, 1, 1, 2, 14, 28, false},
    {"l3_down_1x1", 28, 28, 128, 256, 1, 2, 0, 2, 7, 14, false},
    {"l3_3x3_s2", 28, 28, 128, 256, 3, 2, 1, 2, 14, 14, true},
    {"l3_3x3", 14, 14, 256, 256, 3, 1, 1, 2, 14, 14, false},
    {"l4_down_1x1", 14, 14, 256, 512, 1, 2, 0, 2, 7, 7, false},
    {"l4_3x3_s2", 14, 14, 256, 512, 3, 2, 1, 2, 7, 7, true},
    {"l4_3x3", 7, 7, 512, 512, 3, 1, 1, 2, 7, 7, true},
};

static void* DevAlloc(size_t bytes, const std::vector<int8_t>& host) {
  void* buf = VTABufferAlloc(bytes);
  std::vector<int8_t> zero(bytes, 0);
  memcpy(zero.data(), host.data(), host.size() < bytes ? host.size() : bytes);
  VTABufferCopy(zero.data(), 0, buf, 0, bytes, 1);  // host -> device
  return buf;
}

int main(int argc, char** argv) {
  if (argc < 2) { fprintf(stderr, "usage: %s <out dir> [layer]\n", argv[0]); return 2; }
  std::string out = argv[1];
  int only = argc > 2 ? atoi(argv[2]) : -1;
  void* cmd = VTATLSCommandHandle(0);
  int bad = 0;
  int n = sizeof(kLayers) / sizeof(kLayers[0]);
#if NESTC_USE_VTASIM
  printf("runtime: ETRI simulator (128-bit insns)\n");
#else
  printf("runtime: ETRI ZCU102 board runtime (256-bit insns) -> HLS C model\n");
#endif

  for (int li = 0; li < n; li++) {
    if (only >= 0 && li != only) continue;
    const Layer& L = kLayers[li];
    int oh = (L.H + 2 * L.pad - L.K) / L.stride + 1;
    int ow = (L.W + 2 * L.pad - L.K) / L.stride + 1;
    size_t in_bytes = (size_t)L.H * L.W * L.C;
    size_t k_bytes = (size_t)L.KN * L.K * L.K * L.C;
    size_t out_bytes = (size_t)L.KN * oh * ow;

    // Small values so the int8 outputs spread instead of saturating.
    std::mt19937 rng(1000 + li);
    std::vector<int8_t> in(in_bytes), k(k_bytes);
    for (auto& v : in) v = (int8_t)((int)(rng() % 17) - 8);
    for (auto& v : k) v = (int8_t)((int)(rng() % 17) - 8);
    std::vector<int8_t> bias_bytes(L.KN * 4);
    int32_t* bias = reinterpret_cast<int32_t*>(bias_bytes.data());
    for (int i = 0; i < L.KN; i++) bias[i] = (int32_t)(rng() % 4001) - 2000;
    // shift so that sum ~ sqrt(C*K*K)*25 lands around +-40
    int shift = 0;
    for (double s = 25.0 * __builtin_sqrt((double)L.C * L.K * L.K) / 40.0; s > 1.5; s /= 2) shift++;

    const size_t slack = 64 * 1024;  // catch stores past the end
    void* d_in = DevAlloc(in_bytes, in);
    void* d_k = DevAlloc(k_bytes, k);
    void* d_b = DevAlloc(bias_bytes.size(), bias_bytes);
    void* d_out = DevAlloc(out_bytes + slack, std::vector<int8_t>());

#if !NESTC_USE_VTASIM
    uint64_t i0 = fake_insns, g0 = fake_gemm, a0 = fake_alu, r0 = fake_runs;
#endif
    auto t0 = std::chrono::steady_clock::now();
    convolution_wo_tr((int8_t*)d_in, (int8_t*)d_k, (int32_t*)d_b, (int8_t*)d_out, 1, L.H, L.W,
                      L.C, L.KN, L.K, L.K, L.pad, L.stride, L.relu, true, (uint8_t)shift, oh, ow,
                      cmd, L.nvt, L.tile_h, L.tile_w, 0);
    double secs = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();

    std::vector<int8_t> res(out_bytes + slack);
    VTABufferCopy(d_out, 0, res.data(), 0, res.size(), 2);  // device -> host
    std::string path = out + "/" + std::to_string(li) + "_" + L.name + ".bin";
    FILE* f = fopen(path.c_str(), "wb");
    if (!f) { perror(path.c_str()); return 1; }
    fwrite(res.data(), 1, res.size(), f);
    fclose(f);

    // Independent check: plain CPU conv in the VTA layouts
    //   input  [C/16][H][W][16], kernel [KN/16][C/16][KH][KW][16 out][16 in],
    //   output [KN/16][OH][OW][16]; (sum + bias) >> shift, relu, clip to int8.
    size_t ref_diff = 0;
    {
      int CB = L.C / 16;
      for (int ko = 0; ko < L.KN / 16; ko++)
        for (int oy = 0; oy < oh; oy++)
          for (int ox = 0; ox < ow; ox++)
            for (int o = 0; o < 16; o++) {
              int32_t acc = bias[ko * 16 + o];
              for (int ci = 0; ci < CB; ci++)
                for (int ky = 0; ky < L.K; ky++) {
                  int iy = oy * L.stride - L.pad + ky;
                  if (iy < 0 || iy >= L.H) continue;
                  for (int kx = 0; kx < L.K; kx++) {
                    int ix = ox * L.stride - L.pad + kx;
                    if (ix < 0 || ix >= L.W) continue;
                    const int8_t* ip = &in[(((size_t)ci * L.H + iy) * L.W + ix) * 16];
                    const int8_t* kp =
                        &k[((((size_t)ko * CB + ci) * L.K + ky) * L.K + kx) * 256 + o * 16];
                    for (int c = 0; c < 16; c++) acc += ip[c] * kp[c];
                  }
                }
              int32_t v = acc >> shift;
              if (L.relu && v < 0) v = 0;
              if (v > 127) v = 127;
              if (v < -128) v = -128;
              ref_diff += res[(((size_t)ko * oh + oy) * ow + ox) * 16 + o] != (int8_t)v;
            }
    }

    size_t nz = 0;
    std::set<int> distinct;
    for (size_t i = 0; i < out_bytes; i++) { nz += res[i] != 0; distinct.insert(res[i]); }
    size_t tail = 0;
    for (size_t i = out_bytes; i < res.size(); i++) tail += res[i] != 0;
    printf("%2d %-14s %3dx%3dx%3d -> %3d, k%d s%d p%d, tile %d/%dx%d, relu %d, shift %2d | "
           "out %zu B, nonzero %.0f%%, %zu values, past-end %zu, cpu-ref diff %zu | %.1f s",
           li, L.name, L.H, L.W, L.C, L.KN, L.K, L.stride, L.pad, L.nvt, L.tile_h, L.tile_w,
           (int)L.relu, shift, out_bytes, 100.0 * nz / out_bytes, distinct.size(), tail,
           ref_diff, secs);
#if !NESTC_USE_VTASIM
    printf(" | %llu runs, %llu insns (gemm %llu, alu %llu)",
           (unsigned long long)(fake_runs - r0), (unsigned long long)(fake_insns - i0),
           (unsigned long long)(fake_gemm - g0), (unsigned long long)(fake_alu - a0));
#endif
    printf("\n");
    fflush(stdout);
    if (ref_diff || tail) bad++;
  }
  printf("RESULT %s: %d layers differ from the CPU reference or wrote past the end\n",
         bad ? "FAIL" : "PASS", bad);
  return bad ? 1 : 0;
}
