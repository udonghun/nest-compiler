"""GPT-2 층 번들을 잇는 실행기 소스(gpt2_run.cpp)를 만든다.

번들(VTA 또는 CPU)이 하는 일: 블록마다 Linear 4개(qkv, proj, fc, fc2), 1x1 Conv int8.
실행기가 하는 일(ARM CPU, float, OpenMP): LayerNorm, 어텐션(softmax, 인과 마스크), GELU,
잔차 덧셈, R8 스케일(입력 x/s, 출력 y*t), lm_head(wte), 임베딩(생성 모드).

float 로 남길 층은 out/layers/float.txt 에 적는다(prep_vta.py --float). 그 층은 번들 없이
실행기가 원래 가중치(glue/float.bin)로 계산한다.

번들은 -bundle-api=dynamic 으로 만든다. 크기와 입출력 위치를 <층>_config 에서 읽는다.
VTA 번들이면 -DUSE_VTA 로 빌드한다(<층>_load_module 로 가중치를 CMA 에 올림).

CMA 상주/스트리밍: VTA 층 가중치는 앞에서부터 GPT2_RESIDENT_MB(환경변수, 기본 160) 까지만
CMA 에 계속 올려 두고, 나머지 층은 실행할 때마다 올렸다가(load_module) 바로 내린다
(destroy_module). small(int8 약 85 MB)은 전부 상주, medium(약 290 MB)은 CMA 256 MB 에
다 들어가지 않으므로 일부를 스트리밍한다.

크기는 gpt2cfg.py (환경변수 GPT2_MODEL) 를 따른다.

사용: python gen_glue.py --out out [--seq 32]   -> out/glue/gpt2_run.cpp   (창 단위, S=32 번들)
      python gen_glue.py --out out --kv         -> out/glue/gpt2_kv.cpp    (KV 캐시, S=1 번들)
실행: gpt2_run <번들 폴더> <glue 폴더> <x.bin ...>        시험: x.bin 옆에 .logits 저장
      gpt2_run <번들 폴더> <glue 폴더> --gen N [topk temp seed]
            표준입력의 토큰 번호들(공백 구분) 뒤로 N 개를 생성해 한 줄에 하나씩 출력
            topk 1 이면 가장 높은 토큰만 고른다(greedy)
KV 캐시 실행기(gpt2_kv)도 같은 인자를 받는다. 토큰을 하나씩 처리하며 블록마다 K, V 를 저장하므로
새 토큰은 1행만 계산하고, 문맥은 32 토큰 창이 아니라 최대 1024 토큰(절대 위치)이다.
"""
import argparse, os
from gpt2cfg import NL, D, H, HD

V = 50257
KINDS = (("qkv", D, 3 * D), ("proj", D, D), ("fc", D, 4 * D), ("fc2", 4 * D, D))


def names():
    return [f"l{i}_{k}" for i in range(NL) for k, _, _ in KINDS]


def cpp(seq, floats=frozenset(), kv=False):
    ns = names()
    inc = "\n".join(f'#include "{n}.h"' for n in ns if n not in floats)
    kn = {k: (K, N) for k, K, N in KINDS}

    def row(n):
        K, N = kn[n.split("_")[1]]
        if n in floats:
            return f'  {{"{n}", nullptr, nullptr, nullptr, nullptr, {K}, {N}}}'
        return f'  {{"{n}", {n}, &{n}_config, LOADF({n}), DESTF({n}), {K}, {N}}}'

    tab = ",\n".join(row(n) for n in ns)
    return TEMPLATE.replace("@BODY@", BODY_KV if kv else BODY_WIN).replace("@INC@", inc).replace("@TAB@", tab).replace("@S@", str(seq)) \
        .replace("@D@", str(D)).replace("@H@", str(H)).replace("@HD@", str(HD)) \
        .replace("@V@", str(V)).replace("@NL@", str(NL))


BODY_WIN = r'''  std::vector<float> x(S * D), h(S * D), qkv(S * 3 * D), o(S * D), t(S * D), f(S * 4 * D), lg(V);
  double hsum = 0;
  // 창 하나 계산: x[S*D] (행 0..p 가 유효, 그 뒤 행은 인과 마스크 때문에 영향 없음) -> lg = 위치 p 의 다음 토큰 점수
  auto run_window = [&](int p) {
    for (int b = 0; b < NL; b++) {
      const float *ln1g = &P[(b * 4 + 0) * D], *ln1b = &P[(b * 4 + 1) * D], *ln2g = &P[(b * 4 + 2) * D], *ln2b = &P[(b * 4 + 3) * D];
      layernorm(x.data(), h.data(), ln1g, ln1b, S);
      lin(b * 4 + 0, h.data(), qkv.data());
      // 어텐션: qkv 한 행 = [q(768) | k(768) | v(768)], 헤드 hh 는 각 768 안의 64 칸.
      #pragma omp parallel for collapse(2) schedule(static)
      for (int hh = 0; hh < H; hh++) {
        for (int i = 0; i < S; i++) {
          float sc[S];
          const float *q = &qkv[i * 3 * D + hh * HD];
          float mx = -1e30f;
          for (int j = 0; j <= i; j++) {
            const float *k = &qkv[j * 3 * D + D + hh * HD];
            float s = 0; for (int d = 0; d < HD; d++) s += q[d] * k[d];
            sc[j] = s * (1.0f / std::sqrt((float)HD)); if (sc[j] > mx) mx = sc[j];
          }
          float sum = 0;
          for (int j = 0; j <= i; j++) { sc[j] = std::exp(sc[j] - mx); sum += sc[j]; }
          float *oo = &o[i * D + hh * HD];
          for (int d = 0; d < HD; d++) oo[d] = 0;
          for (int j = 0; j <= i; j++) {
            const float *v = &qkv[j * 3 * D + 2 * D + hh * HD]; float w = sc[j] / sum;
            for (int d = 0; d < HD; d++) oo[d] += w * v[d];
          }
        }
      }
      lin(b * 4 + 1, o.data(), t.data());
      for (int i = 0; i < S * D; i++) x[i] += t[i];
      layernorm(x.data(), h.data(), ln2g, ln2b, S);
      lin(b * 4 + 2, h.data(), f.data());
      #pragma omp parallel for schedule(static)
      for (int i = 0; i < S * 4 * D; i++) { float u = f[i]; f[i] = 0.5f * u * (1.0f + std::tanh(0.7978845608028654f * (u + 0.044715f * u * u * u))); }
      lin(b * 4 + 3, f.data(), t.data());
      for (int i = 0; i < S * D; i++) x[i] += t[i];
    }
    double th = now();
    layernorm(&x[p * D], h.data(), &P[NL * 4 * D], &P[NL * 4 * D + D], 1);
    head_logits(head.data(), h.data(), lg.data());
    hsum += now() - th;
  };

  if (std::string(argv[3]) == "--gen") {
    // 생성: 표준입력 토큰 뒤로 N 개. 창은 최근 S 토큰이고 위치는 창 안에서 0부터 센다.
    int N = argc > 4 ? atoi(argv[4]) : 20, topk = argc > 5 ? atoi(argv[5]) : 40;
    float temp = argc > 6 ? (float)atof(argv[6]) : 0.8f; unsigned seed = argc > 7 ? (unsigned)atoi(argv[7]) : 1234u;
    std::mt19937 rng(seed);
    std::vector<int> ids; int v;
    while (std::cin >> v) if (v >= 0 && v < V) ids.push_back(v);
    if (ids.empty()) { fprintf(stderr, "입력 토큰 없음\n"); return 2; }
    double tg = now();
    for (int g = 0; g < N; g++) {
      int n = ids.size(), st = std::max(0, n - S), p = n - st - 1;
      std::fill(x.begin(), x.end(), 0.0f);
      for (int i = st; i < n; i++) for (int d = 0; d < D; d++)
        x[(i - st) * D + d] = head[(size_t)ids[i] * D + d] + wpe[(size_t)(i - st) * D + d];
      run_window(p);
      int next;
      if (topk <= 1) { next = std::max_element(lg.begin(), lg.end()) - lg.begin(); }
      else {
        std::vector<int> idx(V); for (int k = 0; k < V; k++) idx[k] = k;
        std::partial_sort(idx.begin(), idx.begin() + topk, idx.end(), [&](int a, int b) { return lg[a] > lg[b]; });
        std::vector<double> pr(topk); double mx = lg[idx[0]];
        for (int k = 0; k < topk; k++) pr[k] = std::exp((lg[idx[k]] - mx) / temp);
        std::discrete_distribution<int> dd(pr.begin(), pr.end()); next = idx[dd(rng)];
      }
      ids.push_back(next);
      printf("%d\n", next); fflush(stdout);
    }
    fprintf(stderr, "생성 %d 토큰, 토큰당 %.0f ms\n", N, (now() - tg) / N);
  } else {
    double tsum = 0;
    for (int ai = 3; ai < argc; ai++) {
      readf(argv[ai], x.data(), S * D * 4);
      double ts = now();
      run_window(S - 1);
      int best = 0; for (int k = 1; k < V; k++) if (lg[k] > lg[best]) best = k;
      double ms = now() - ts; tsum += ms;
      printf("%s top1=%d %.1f ms\n", argv[ai], best, ms);
      std::string of = std::string(argv[ai]) + ".logits";
      FILE *fp = fopen(of.c_str(), "wb"); fwrite(lg.data(), 4, V, fp); fclose(fp);
    }
    int n = argc - 3; double lsum = 0, fsum = 0;
    for (int i = 0; i < NLAYER; i++) (L[i].run ? lsum : fsum) += L[i].ms;
    printf("창당 평균 %.1f ms = VTA 층 %.1f ms + float 층 %.1f ms + head %.1f ms + 나머지(LN·어텐션·GELU) %.1f ms\n",
           tsum / n, lsum / n, fsum / n, hsum / n, (tsum - lsum - fsum - hsum) / n);
    kind_report(n);
  }
'''

BODY_KV = r'''  // KV 캐시: 블록마다 지난 토큰의 K, V 를 [CTX][D] 로 둔다. 새 토큰은 1행만 계산한다(S = 1 번들).
  // 위치는 0 부터 CTX-1 까지 절대 위치(원래 GPT-2 와 같다). 값으로 채우지 않아 쓰는 만큼만 메모리를 차지한다.
  const int CTX = 1024;
  std::vector<float> x(D), h(D), qkv(3 * D), o(D), t(D), f(4 * D), lg(V);
  std::unique_ptr<float[]> Kc(new float[(size_t)NL * CTX * D]), Vc(new float[(size_t)NL * CTX * D]);
  double hsum = 0;
  // x[D] = 위치 pos 토큰의 임베딩(+위치). logits 가 참이면 끝에 lg 를 채운다.
  auto step = [&](int pos, bool logits) {
    for (int b = 0; b < NL; b++) {
      const float *ln1g = &P[(b * 4 + 0) * D], *ln1b = &P[(b * 4 + 1) * D], *ln2g = &P[(b * 4 + 2) * D], *ln2b = &P[(b * 4 + 3) * D];
      layernorm(x.data(), h.data(), ln1g, ln1b, 1);
      lin(b * 4 + 0, h.data(), qkv.data());
      float *K0 = &Kc[(size_t)b * CTX * D], *V0 = &Vc[(size_t)b * CTX * D];
      memcpy(K0 + (size_t)pos * D, &qkv[D], D * sizeof(float));
      memcpy(V0 + (size_t)pos * D, &qkv[2 * D], D * sizeof(float));
      #pragma omp parallel for schedule(static)
      for (int hh = 0; hh < H; hh++) {
        std::vector<float> sc(pos + 1);
        const float *q = &qkv[hh * HD];
        float mx = -1e30f;
        for (int j = 0; j <= pos; j++) {
          const float *k = K0 + (size_t)j * D + hh * HD;
          float s = 0; for (int d = 0; d < HD; d++) s += q[d] * k[d];
          sc[j] = s * (1.0f / std::sqrt((float)HD)); if (sc[j] > mx) mx = sc[j];
        }
        float sum = 0;
        for (int j = 0; j <= pos; j++) { sc[j] = std::exp(sc[j] - mx); sum += sc[j]; }
        float *oo = &o[hh * HD];
        for (int d = 0; d < HD; d++) oo[d] = 0;
        for (int j = 0; j <= pos; j++) {
          const float *v = V0 + (size_t)j * D + hh * HD; float w = sc[j] / sum;
          for (int d = 0; d < HD; d++) oo[d] += w * v[d];
        }
      }
      lin(b * 4 + 1, o.data(), t.data());
      for (int i = 0; i < D; i++) x[i] += t[i];
      layernorm(x.data(), h.data(), ln2g, ln2b, 1);
      lin(b * 4 + 2, h.data(), f.data());
      #pragma omp parallel for schedule(static)
      for (int i = 0; i < 4 * D; i++) { float u = f[i]; f[i] = 0.5f * u * (1.0f + std::tanh(0.7978845608028654f * (u + 0.044715f * u * u * u))); }
      lin(b * 4 + 3, f.data(), t.data());
      for (int i = 0; i < D; i++) x[i] += t[i];
    }
    if (!logits) return;
    double th = now();
    layernorm(x.data(), h.data(), &P[NL * 4 * D], &P[NL * 4 * D + D], 1);
    head_logits(head.data(), h.data(), lg.data());
    hsum += now() - th;
  };
  auto emb = [&](int id, int pos) { for (int d = 0; d < D; d++) x[d] = head[(size_t)id * D + d] + wpe[(size_t)pos * D + d]; };

  if (std::string(argv[3]) == "--gen") {
    // 생성: 표준입력 토큰을 한 개씩 캐시에 넣은 뒤(프롬프트) N 개를 만든다. 합이 CTX 를 넘으면 앞을 버린다.
    int N = argc > 4 ? atoi(argv[4]) : 20, topk = argc > 5 ? atoi(argv[5]) : 40;
    float temp = argc > 6 ? (float)atof(argv[6]) : 0.8f; unsigned seed = argc > 7 ? (unsigned)atoi(argv[7]) : 1234u;
    std::mt19937 rng(seed);
    std::vector<int> ids; int v;
    while (std::cin >> v) if (v >= 0 && v < V) ids.push_back(v);
    if (ids.empty()) { fprintf(stderr, "입력 토큰 없음\n"); return 2; }
    N = std::max(1, std::min(N, CTX - 1));
    if ((int)ids.size() + N > CTX) ids.erase(ids.begin(), ids.end() - (CTX - N));
    double tp = now();
    int n0 = ids.size();
    for (int i = 0; i < n0; i++) { emb(ids[i], i); step(i, i == n0 - 1); }
    double tpre = now() - tp, tg = now();
    for (int g = 0; g < N; g++) {
      int next;
      if (topk <= 1) { next = std::max_element(lg.begin(), lg.end()) - lg.begin(); }
      else {
        std::vector<int> idx(V); for (int k = 0; k < V; k++) idx[k] = k;
        std::partial_sort(idx.begin(), idx.begin() + topk, idx.end(), [&](int a, int b) { return lg[a] > lg[b]; });
        std::vector<double> pr(topk); double mx = lg[idx[0]];
        for (int k = 0; k < topk; k++) pr[k] = std::exp((lg[idx[k]] - mx) / temp);
        std::discrete_distribution<int> dd(pr.begin(), pr.end()); next = idx[dd(rng)];
      }
      ids.push_back(next);
      printf("%d\n", next); fflush(stdout);
      if (g + 1 < N) { emb(next, ids.size() - 1); step(ids.size() - 1, true); }
    }
    fprintf(stderr, "생성 %d 토큰, 토큰당 %.0f ms (KV 캐시, 프롬프트 %d 토큰 %.0f ms)\n",
            N, N > 1 ? (now() - tg) / (N - 1) : 0.0, n0, tpre);
  } else {
    // 시험: x.bin(창 [R][D], 위치 포함 임베딩)을 한 행씩 캐시에 넣고 마지막 행 뒤 다음 토큰을 본다.
    double tsum = 0; int ntok = 0;
    std::vector<float> xb((size_t)CTX * D);
    for (int ai = 3; ai < argc; ai++) {
      FILE *fp = fopen(argv[ai], "rb");
      if (!fp) { fprintf(stderr, "읽기 실패 %s\n", argv[ai]); return 3; }
      int R = fread(xb.data(), 4, xb.size(), fp) / D; fclose(fp);
      double ts = now();
      for (int r = 0; r < R; r++) { memcpy(x.data(), &xb[(size_t)r * D], D * sizeof(float)); step(r, r == R - 1); }
      int best = 0; for (int k = 1; k < V; k++) if (lg[k] > lg[best]) best = k;
      double ms = now() - ts; tsum += ms; ntok += R;
      printf("%s top1=%d %.1f ms\n", argv[ai], best, ms);
      std::string of = std::string(argv[ai]) + ".logits";
      FILE *op = fopen(of.c_str(), "wb"); fwrite(lg.data(), 4, V, op); fclose(op);
    }
    double lsum = 0, fsum = 0;
    for (int i = 0; i < NLAYER; i++) (L[i].run ? lsum : fsum) += L[i].ms;
    printf("토큰당 평균 %.1f ms = VTA 층 %.1f ms + float 층 %.1f ms + 나머지(LN·어텐션·GELU) %.1f ms (KV 캐시 %d 토큰, head 는 창 끝에서만 %.1f ms)\n",
           tsum / ntok, lsum / ntok, fsum / ntok, (tsum - lsum - fsum - hsum) / ntok, ntok, hsum / (argc - 3));
    kind_report(ntok);
  }
'''

TEMPLATE = r'''// 자동 생성: gen_glue.py. 손으로 고치지 않는다.
#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <iostream>
#include <memory>
#include <random>
#include <string>
#include <vector>
@INC@
#ifdef USE_VTA
#include "VTARuntime.h"
#define LOADF(n) n##_load_module
#define DESTF(n) n##_destroy_module
#else
#define LOADF(n) nullptr
#define DESTF(n) nullptr
#endif
#ifndef _GLOW_BUNDLE_COMMON_DEFS
struct SymbolTableEntry { const char *name; uint64_t offset; uint64_t size; char kind; };
struct BundleConfig { uint64_t constantWeightVarsMemSize, mutableWeightVarsMemSize, activationsMemSize, alignment, numSymbols; const SymbolTableEntry *symbolTable; };
#endif

static const int S = @S@, D = @D@, H = @H@, HD = @HD@, V = @V@, NL = @NL@;
typedef int (*RunF)(uint8_t *, uint8_t *, uint8_t *);
struct Layer {
  const char *name; RunF run; BundleConfig *cfg; void (*load)(uint8_t *); void (*dest)(); int K, N;
  uint8_t *c, *m, *a; size_t xoff, yoff; std::vector<float> s, t; double ms;
  bool stream;  // true 면 실행할 때마다 CMA 에 올렸다 내린다
  std::vector<float> W, b;  // float 층: W[N*K], b[N]
};
static Layer L[] = {
@TAB@
};
static const int NLAYER = sizeof(L) / sizeof(L[0]);

static uint8_t *alloc(size_t n) { void *p = nullptr; if (posix_memalign(&p, 64, n ? n : 64)) exit(2); memset(p, 0, n ? n : 64); return (uint8_t *)p; }
static void readf(const std::string &f, void *b, size_t n) {
  FILE *fp = fopen(f.c_str(), "rb");
  if (!fp || fread(b, 1, n, fp) != n) { fprintf(stderr, "읽기 실패 %s\n", f.c_str()); exit(3); }
  fclose(fp);
}
static double now() { return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now().time_since_epoch()).count(); }
static size_t symoff(BundleConfig *c, const char *nm) {
  for (uint64_t i = 0; i < c->numSymbols; i++) if (!strcmp(c->symbolTable[i].name, nm)) return c->symbolTable[i].offset;
  fprintf(stderr, "심볼 없음 %s\n", nm); exit(4);
}

static double STREAM_MS = 0;  // 스트리밍 층을 CMA 에 올리고 내리는 데 쓴 시간 (VTA 층 시간에 포함됨)
// 층 실행: in[S*K] -> out[S*N].
static void lin(int li, const float *in, float *out) {
  Layer &l = L[li];
  double t0 = now();
  if (!l.run) {  // float 층 (ARM CPU, 원래 가중치)
    #pragma omp parallel for schedule(static)
    for (int n = 0; n < l.N; n++) {
      const float *w = &l.W[(size_t)n * l.K];
      for (int r = 0; r < S; r++) {
        const float *xr = in + r * l.K; float acc = l.b[n];
        for (int k = 0; k < l.K; k++) acc += w[k] * xr[k];
        out[r * l.N + n] = acc;
      }
    }
    l.ms += now() - t0;
    return;
  }
  // VTA(또는 CPU) 번들. R8: 입력은 s 로 나누고 출력은 t 를 곱한다.
  float *x = (float *)(l.m + l.xoff);
  for (int r = 0; r < S; r++) for (int k = 0; k < l.K; k++) x[r * l.K + k] = in[r * l.K + k] / l.s[k];
  double tl = now();
  if (l.stream && l.load) l.load(l.c);
  double tr = now();
  int rc = l.run(l.c, l.m, l.a);
  double td = now();
  if (l.stream && l.dest) l.dest();
  if (l.stream) STREAM_MS += (tr - tl) + (now() - td);
  if (rc != 0) fprintf(stderr, "  (경고) %s 반환 %d\n", l.name, rc);
  const float *y = (const float *)(l.m + l.yoff);
  for (int r = 0; r < S; r++) for (int n = 0; n < l.N; n++) out[r * l.N + n] = y[r * l.N + n] * l.t[n];
  l.ms += now() - t0;
}

// VTA 층 시간을 종류별로(qkv/proj/fc/fc2) n 으로 나눠 찍는다. 가중치 크기 비는 3:1:4:4.
static void kind_report(double n) {
  double s[4] = {0, 0, 0, 0};
  for (int i = 0; i < NLAYER; i++) if (L[i].run) s[i % 4] += L[i].ms;
  printf("VTA 층 종류별 qkv %.1f, proj %.1f, fc %.1f, fc2 %.1f ms\n", s[0] / n, s[1] / n, s[2] / n, s[3] / n);
  printf("VTA 층 중 스트리밍(CMA 올리기·내리기) %.1f ms\n", STREAM_MS / n);
}

// lm_head (wte 전치, [V][D]) 계산. 2단계:
//  1) int8 가중치(행마다 스케일 max|w|/127) x int16 입력(벡터 하나에 스케일 하나), int32 누산으로 전체 점수를 어림한다.
//     읽을 메모리가 float 의 1/4 이다.
//  2) 어림 점수 상위 HEAD_K(512) 개만 원래 float 가중치로 다시 계산해 덮어쓴다.
// GPT-2 은닉값에는 아주 큰 차원(예: 496번 |h| 300 이상)이 있어 int8 만으로는 다음 토큰이 약 20% 바뀐다(서버 시뮬레이션).
// 상위 512 개를 다시 계산하면 3840 위치에서 다음 토큰이 float 와 전부 같았고 top-40 도 전부 후보 안에 있었다.
// GPT2_HEAD=f32 이면 전부 float 로 계산한다(비트 단위 대조용).
static std::vector<int8_t> HQ; static std::vector<float> HS; static int HEAD8 = -1;
static void head_prep(const float *head) {
  const char *e = getenv("GPT2_HEAD");
  HEAD8 = (e && std::string(e) == "f32") ? 0 : 1;
  if (!HEAD8) return;
  HQ.resize((size_t)V * D); HS.resize(V);
  #pragma omp parallel for schedule(static)
  for (int k = 0; k < V; k++) {
    const float *w = &head[(size_t)k * D]; float m = 0;
    for (int d = 0; d < D; d++) m = std::max(m, std::fabs(w[d]));
    float sc = m > 0 ? m / 127.0f : 1.0f; HS[k] = sc;
    for (int d = 0; d < D; d++) HQ[(size_t)k * D + d] = (int8_t)std::lrint(w[d] / sc);
  }
}
static void head_logits(const float *head, const float *h, float *lg) {
  if (!HEAD8) {
    #pragma omp parallel for schedule(static)
    for (int k = 0; k < V; k++) { const float *w = &head[(size_t)k * D]; float s = 0; for (int d = 0; d < D; d++) s += w[d] * h[d]; lg[k] = s; }
    return;
  }
  // |누산| <= 127 * LIM * D 가 int32 를 넘지 않게 LIM 을 정한다.
  const int LIM = std::min(16383, (int)(2147483647.0 / (127.0 * D)));
  float m = 0; for (int d = 0; d < D; d++) m = std::max(m, std::fabs(h[d]));
  float sh = m > 0 ? m / LIM : 1.0f;
  std::vector<int16_t> hq(D); for (int d = 0; d < D; d++) hq[d] = (int16_t)std::lrint(h[d] / sh);
  const int16_t *q = hq.data();
  #pragma omp parallel for schedule(static)
  for (int k = 0; k < V; k++) {
    const int8_t *w = &HQ[(size_t)k * D]; int32_t acc = 0;
    for (int d = 0; d < D; d++) acc += (int32_t)w[d] * q[d];
    lg[k] = acc * HS[k] * sh;
  }
  const int HEAD_K = 512;
  static std::vector<int> idx(V);
  for (int k = 0; k < V; k++) idx[k] = k;
  std::nth_element(idx.begin(), idx.begin() + HEAD_K, idx.end(), [&](int a, int b) { return lg[a] > lg[b]; });
  #pragma omp parallel for schedule(static)
  for (int i = 0; i < HEAD_K; i++) {
    int k = idx[i]; const float *w = &head[(size_t)k * D]; float s = 0;
    for (int d = 0; d < D; d++) s += w[d] * h[d];
    lg[k] = s;
  }
}

static void layernorm(const float *x, float *y, const float *g, const float *b, int rows) {
  for (int r = 0; r < rows; r++) {
    const float *xr = x + r * D; float *yr = y + r * D;
    double mu = 0, var = 0;
    for (int i = 0; i < D; i++) mu += xr[i];
    mu /= D;
    for (int i = 0; i < D; i++) { double d = xr[i] - mu; var += d * d; }
    float inv = 1.0f / std::sqrt((float)(var / D) + 1e-5f);
    for (int i = 0; i < D; i++) yr[i] = (float)(xr[i] - mu) * inv * g[i] + b[i];
  }
}

int main(int argc, char **argv) {
  if (argc < 4) { fprintf(stderr, "사용: %s <번들 폴더> <glue 폴더> <x.bin ...> | --gen N [topk temp seed]\n", argv[0]); return 2; }
  std::string dir = argv[1], gd = argv[2];
  std::vector<float> P(NL * 4 * D + 2 * D), head((size_t)V * D), wpe((size_t)1024 * D);
  readf(gd + "/glue.bin", P.data(), P.size() * 4);
  readf(gd + "/head.bin", head.data(), head.size() * 4);
  readf(gd + "/wpe.bin", wpe.data(), wpe.size() * 4);
  head_prep(head.data());
  FILE *sf = fopen((gd + "/st.bin").c_str(), "rb");
  FILE *ff = fopen((gd + "/float.bin").c_str(), "rb");
  if (!sf) { fprintf(stderr, "st.bin 없음\n"); return 3; }
#ifdef USE_VTA
  initVTARuntime();
#endif
  double t0 = now();
  int nf = 0, nstream = 0;
  const char *rmb = getenv("GPT2_RESIDENT_MB");
  double budget = (rmb ? atof(rmb) : 160.0) * 1048576.0, used = 0, streamed = 0;
  for (int i = 0; i < NLAYER; i++) {
    Layer &l = L[i];
    l.ms = 0; l.stream = false;
    if (!l.run) {
      nf++;
      l.W.resize((size_t)l.N * l.K); l.b.resize(l.N);
      if (!ff || fread(l.W.data(), 4, l.W.size(), ff) != l.W.size() || fread(l.b.data(), 4, l.N, ff) != (size_t)l.N) {
        fprintf(stderr, "float.bin 짧음 (%s)\n", l.name); return 3; }
      continue;
    }
    l.c = alloc(l.cfg->constantWeightVarsMemSize); l.m = alloc(l.cfg->mutableWeightVarsMemSize);
    l.a = alloc(l.cfg->activationsMemSize); l.xoff = symoff(l.cfg, "x"); l.yoff = symoff(l.cfg, "y");
    readf(dir + "/" + l.name + "/" + l.name + ".weights.bin", l.c, l.cfg->constantWeightVarsMemSize);
    double sz = (double)l.cfg->constantWeightVarsMemSize;
    if (used + sz <= budget) { used += sz; if (l.load) l.load(l.c); }
    else { l.stream = true; nstream++; streamed += sz; }
    l.s.resize(l.K); l.t.resize(l.N);
    if (fread(l.s.data(), 4, l.K, sf) != (size_t)l.K || fread(l.t.data(), 4, l.N, sf) != (size_t)l.N) { fprintf(stderr, "st.bin 짧음\n"); return 3; }
  }
  fclose(sf); if (ff) fclose(ff);
  fprintf(stderr, "적재 %.0f ms (VTA 층 %d개, float 층 %d개, CMA 상주 %.0f MB, 스트리밍 %d개 %.0f MB)\n",
          now() - t0, NLAYER - nf, nf, used / 1048576.0, nstream, streamed / 1048576.0);

@BODY@  for (int i = 0; i < NLAYER; i++) if (L[i].dest && !L[i].stream) L[i].dest();
#ifdef USE_VTA
  destroyVTARuntime();
#endif
  return 0;
}
'''


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="out"); ap.add_argument("--seq", type=int, default=32)
    ap.add_argument("--kv", action="store_true", help="KV 캐시 실행기 gpt2_kv.cpp (S=1 번들용)")
    a = ap.parse_args()
    d = os.path.join(a.out, "glue"); os.makedirs(d, exist_ok=True)
    fp = os.path.join(a.out, "layers", "float.txt")
    floats = open(fp).read().split() if os.path.exists(fp) else []
    name, seq = ("gpt2_kv.cpp", 1) if a.kv else ("gpt2_run.cpp", a.seq)
    with open(os.path.join(d, name), "w", encoding="utf-8", newline="\n") as f:
        f.write(cpp(seq, frozenset(floats), a.kv))
    print("ok", os.path.join(d, name), "float 층:", " ".join(floats) or "없음")


if __name__ == "__main__":
    main()
