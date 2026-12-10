"""GPT-2 층 번들 48개를 잇는 실행기 소스(gpt2_run.cpp)를 만든다.

번들(VTA 또는 CPU)이 하는 일: 블록마다 Linear 4개(qkv, proj, fc, fc2), 1x1 Conv int8.
실행기가 하는 일(ARM CPU, float): LayerNorm, 어텐션(softmax 포함), GELU, 잔차 덧셈,
R8 스케일(입력 x/s, 출력 y*t), 마지막 lm_head(wte, 마지막 위치 하나).

번들은 -bundle-api=dynamic 으로 만든다. 크기와 입출력 위치를 <층>_config 에서 읽는다.
VTA 번들이면 -DUSE_VTA 로 빌드한다(<층>_load_module 로 가중치를 CMA 에 올림).

사용: python gen_glue.py --out out [--seq 32]   -> out/glue/gpt2_run.cpp
실행: gpt2_run <번들 폴더> <glue 폴더> <x.bin ...>   (x.bin 옆에 .logits 저장)
"""
import argparse, os

NL, D, H, HD, V = 12, 768, 12, 64, 50257
KINDS = (("qkv", D, 3 * D), ("proj", D, D), ("fc", D, 4 * D), ("fc2", 4 * D, D))


def names():
    return [f"l{i}_{k}" for i in range(NL) for k, _, _ in KINDS]


def cpp(seq):
    ns = names()
    inc = "\n".join(f'#include "{n}.h"' for n in ns)
    kn = {k: (K, N) for k, K, N in KINDS}
    tab = ",\n".join(f'  {{"{n}", {n}, &{n}_config, LOADF({n}), DESTF({n}), {kn[n.split("_")[1]][0]}, {kn[n.split("_")[1]][1]}}}'
                     for n in ns)
    return f'''// 자동 생성: gen_glue.py. 손으로 고치지 않는다.
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
{inc}
#ifdef USE_VTA
#include "VTARuntime.h"
#define LOADF(n) n##_load_module
#define DESTF(n) n##_destroy_module
#else
#define LOADF(n) nullptr
#define DESTF(n) nullptr
#endif

static const int S = {seq}, D = {D}, H = {H}, HD = {HD}, V = {V}, NL = {NL};
typedef int (*RunF)(uint8_t *, uint8_t *, uint8_t *);
struct Layer {{
  const char *name; RunF run; BundleConfig *cfg; void (*load)(uint8_t *); void (*dest)(); int K, N;
  uint8_t *c, *m, *a; size_t xoff, yoff; std::vector<float> s, t; double ms;
}};
static Layer L[] = {{
{tab}
}};
static const int NLAYER = sizeof(L) / sizeof(L[0]);

static uint8_t *alloc(size_t n) {{ void *p = nullptr; if (posix_memalign(&p, 64, n ? n : 64)) exit(2); memset(p, 0, n ? n : 64); return (uint8_t *)p; }}
static void readf(const std::string &f, void *b, size_t n) {{
  FILE *fp = fopen(f.c_str(), "rb");
  if (!fp || fread(b, 1, n, fp) != n) {{ fprintf(stderr, "읽기 실패 %s\\n", f.c_str()); exit(3); }}
  fclose(fp);
}}
static double now() {{ return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now().time_since_epoch()).count(); }}
static size_t symoff(BundleConfig *c, const char *nm) {{
  for (uint64_t i = 0; i < c->numSymbols; i++) if (!strcmp(c->symbolTable[i].name, nm)) return c->symbolTable[i].offset;
  fprintf(stderr, "심볼 없음 %s\\n", nm); exit(4);
}}

// 층 실행: in[S*K] -> out[S*N]. R8: 입력은 s 로 나누고 출력은 t 를 곱한다.
static void lin(int li, const float *in, float *out) {{
  Layer &l = L[li];
  float *x = (float *)(l.m + l.xoff);
  for (int r = 0; r < S; r++) for (int k = 0; k < l.K; k++) x[r * l.K + k] = in[r * l.K + k] / l.s[k];
  double t0 = now();
  int rc = l.run(l.c, l.m, l.a);
  l.ms += now() - t0;
  if (rc != 0) fprintf(stderr, "  (경고) %s 반환 %d\\n", l.name, rc);
  const float *y = (const float *)(l.m + l.yoff);
  for (int r = 0; r < S; r++) for (int n = 0; n < l.N; n++) out[r * l.N + n] = y[r * l.N + n] * l.t[n];
}}

static void layernorm(const float *x, float *y, const float *g, const float *b, int rows) {{
  for (int r = 0; r < rows; r++) {{
    const float *xr = x + r * D; float *yr = y + r * D;
    double mu = 0, var = 0;
    for (int i = 0; i < D; i++) mu += xr[i];
    mu /= D;
    for (int i = 0; i < D; i++) {{ double d = xr[i] - mu; var += d * d; }}
    float inv = 1.0f / std::sqrt((float)(var / D) + 1e-5f);
    for (int i = 0; i < D; i++) yr[i] = (float)(xr[i] - mu) * inv * g[i] + b[i];
  }}
}}

int main(int argc, char **argv) {{
  if (argc < 4) {{ fprintf(stderr, "사용: %s <번들 폴더> <glue 폴더> <x.bin ...>\\n", argv[0]); return 2; }}
  std::string dir = argv[1], gd = argv[2];
  std::vector<float> P(NL * 4 * D + 2 * D), head((size_t)V * D);
  readf(gd + "/glue.bin", P.data(), P.size() * 4);
  readf(gd + "/head.bin", head.data(), head.size() * 4);
  FILE *sf = fopen((gd + "/st.bin").c_str(), "rb");
  if (!sf) {{ fprintf(stderr, "st.bin 없음\\n"); return 3; }}
#ifdef USE_VTA
  initVTARuntime();
#endif
  double t0 = now();
  for (int i = 0; i < NLAYER; i++) {{
    Layer &l = L[i];
    l.c = alloc(l.cfg->constantWeightVarsMemSize); l.m = alloc(l.cfg->mutableWeightVarsMemSize);
    l.a = alloc(l.cfg->activationsMemSize); l.xoff = symoff(l.cfg, "x"); l.yoff = symoff(l.cfg, "y"); l.ms = 0;
    readf(dir + "/" + l.name + "/" + l.name + ".weights.bin", l.c, l.cfg->constantWeightVarsMemSize);
    if (l.load) l.load(l.c);
    l.s.resize(l.K); l.t.resize(l.N);
    if (fread(l.s.data(), 4, l.K, sf) != (size_t)l.K || fread(l.t.data(), 4, l.N, sf) != (size_t)l.N) {{ fprintf(stderr, "st.bin 짧음\\n"); return 3; }}
  }}
  fclose(sf);
  printf("적재 %.0f ms (층 번들 %d개)\\n", now() - t0, NLAYER);

  std::vector<float> x(S * D), h(S * D), qkv(S * 3 * D), o(S * D), t(S * D), f(S * 4 * D), sc(S), lg(V);
  double tsum = 0, hsum = 0;
  for (int ai = 3; ai < argc; ai++) {{
    readf(argv[ai], x.data(), S * D * 4);
    double ts = now();
    for (int b = 0; b < NL; b++) {{
      const float *ln1g = &P[(b * 4 + 0) * D], *ln1b = &P[(b * 4 + 1) * D], *ln2g = &P[(b * 4 + 2) * D], *ln2b = &P[(b * 4 + 3) * D];
      layernorm(x.data(), h.data(), ln1g, ln1b, S);
      lin(b * 4 + 0, h.data(), qkv.data());
      // 어텐션: qkv 한 행 = [q(768) | k(768) | v(768)], 헤드 hh 는 각 768 안의 64 칸. 인과 마스크.
      for (int hh = 0; hh < H; hh++) {{
        for (int i = 0; i < S; i++) {{
          const float *q = &qkv[i * 3 * D + hh * HD];
          float mx = -1e30f;
          for (int j = 0; j <= i; j++) {{
            const float *k = &qkv[j * 3 * D + D + hh * HD];
            float s = 0; for (int d = 0; d < HD; d++) s += q[d] * k[d];
            sc[j] = s * 0.125f; if (sc[j] > mx) mx = sc[j];
          }}
          float sum = 0;
          for (int j = 0; j <= i; j++) {{ sc[j] = std::exp(sc[j] - mx); sum += sc[j]; }}
          float *oo = &o[i * D + hh * HD];
          for (int d = 0; d < HD; d++) oo[d] = 0;
          for (int j = 0; j <= i; j++) {{
            const float *v = &qkv[j * 3 * D + 2 * D + hh * HD]; float w = sc[j] / sum;
            for (int d = 0; d < HD; d++) oo[d] += w * v[d];
          }}
        }}
      }}
      lin(b * 4 + 1, o.data(), t.data());
      for (int i = 0; i < S * D; i++) x[i] += t[i];
      layernorm(x.data(), h.data(), ln2g, ln2b, S);
      lin(b * 4 + 2, h.data(), f.data());
      for (auto &u : f) u = 0.5f * u * (1.0f + std::tanh(0.7978845608028654f * (u + 0.044715f * u * u * u)));
      lin(b * 4 + 3, f.data(), t.data());
      for (int i = 0; i < S * D; i++) x[i] += t[i];
    }}
    double th = now();
    layernorm(&x[(S - 1) * D], h.data(), &P[NL * 4 * D], &P[NL * 4 * D + D], 1);
    for (int k = 0; k < V; k++) {{ const float *w = &head[(size_t)k * D]; float s = 0; for (int d = 0; d < D; d++) s += w[d] * h[d]; lg[k] = s; }}
    hsum += now() - th;
    int best = 0; for (int k = 1; k < V; k++) if (lg[k] > lg[best]) best = k;
    double ms = now() - ts; tsum += ms;
    printf("%s top1=%d %.1f ms\\n", argv[ai], best, ms);
    std::string of = std::string(argv[ai]) + ".logits";
    FILE *fp = fopen(of.c_str(), "wb"); fwrite(lg.data(), 4, V, fp); fclose(fp);
  }}
  int n = argc - 3; double lsum = 0; for (int i = 0; i < NLAYER; i++) lsum += L[i].ms;
  printf("창당 평균 %.1f ms = 층 번들 %.1f ms + head %.1f ms + 나머지(LN·어텐션·GELU) %.1f ms\\n",
         tsum / n, lsum / n, hsum / n, (tsum - lsum - hsum) / n);
  for (int i = 0; i < NLAYER; i++) if (L[i].dest) L[i].dest();
#ifdef USE_VTA
  destroyVTARuntime();
#endif
  return 0;
}}
'''


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="out"); ap.add_argument("--seq", type=int, default=32)
    a = ap.parse_args()
    d = os.path.join(a.out, "glue"); os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, "gpt2_run.cpp"), "w") as f:
        f.write(cpp(a.seq))
    print("ok", d)


if __name__ == "__main__":
    main()
