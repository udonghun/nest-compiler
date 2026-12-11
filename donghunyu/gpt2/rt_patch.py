"""VTA 런타임 VTABundle.cpp 사본에 GPT-2 용 변경을 넣는다(보드 board-gpt2.sh 가 부른다).

  python3 rt_patch.py <최소 타일> <원본 VTABundle.cpp> <출력 .cpp>

1) conv_kernel 의 최소 출력 타일 MIN_W_SIZE, MIN_H_SIZE (원래 7) 를 바꾼다.
   GPT-2 의 Linear 는 1x1 Conv 이고 출력 타일이 1x32(창) 또는 1x1(KV 캐시) 이라, 7x7 로 채우면
   실제 행의 7배·49배를 VTA 가 계산한다.
2) conv_kernel 이 한 번에 맡는 필터 블록 수(nFilterinLoop) 상한에 bias 자리를 넣는다.
   누산기(ACC 2048칸)에 타일 x nFilterinLoop 칸을 쓰고 그 바로 뒤에 bias 를 nFilterinLoop 칸 올리는데,
   원래 상한은 ACC/타일 이라 bias 가 범위를 넘을 수 있다(1x32 타일, 출력 3072 채널이면 2048+64).
   상한을 ACC/(타일+1) 로 바꾼다. 7x7 이상 타일에서는 대부분 같은 값이 나온다.
"""
import sys

mint, src, dst = int(sys.argv[1]), sys.argv[2], sys.argv[3]
s = open(src, encoding="utf-8", errors="surrogateescape", newline="").read()


def rep(a, b):
    global s
    if s.count(a) != 1:
        sys.exit(f"rt_patch: 찾지 못함 ({s.count(a)}번): {a[:60]}")
    s = s.replace(a, b)


rep("#define MIN_W_SIZE 7\n", f"#define MIN_W_SIZE {mint}\n")
rep("#define MIN_H_SIZE 7\n", f"#define MIN_H_SIZE {mint}\n")
rep("""  nFilterinLoop = min(nFilterinLoop, ACC_MEM_ENTRY / nVirtualThread /
                                         max(resizedOutTileH, (uint32_t)MIN_H_SIZE) /
                                         max(resizedOutTileW, (uint32_t)MIN_W_SIZE));""",
    """  nFilterinLoop = min(nFilterinLoop, ACC_MEM_ENTRY / nVirtualThread /
                                         (max(resizedOutTileH, (uint32_t)MIN_H_SIZE) *
                                          max(resizedOutTileW, (uint32_t)MIN_W_SIZE) + 1));""")

# 3) 1x1 Conv(= Linear) 전용 경로 conv_fc. 기본으로 켠다: 버퍼는 타일이 1행이면 한 벌, 여러 행이면 두 벌
#    (보드 실측 small: KV 한 벌 53 ms / 두 벌 58 ms, 창 단위 한 벌 136 ms / 두 벌 125 ms).
#    환경변수 NESTC_VTA_FC=0 이면 끄고(원래 conv_kernel), 1 또는 2 면 버퍼 수를 정한다.
#    원래 conv_kernel 은 입력 채널 블록(16) 하나마다 가중치를 필터 블록 수만큼 256 B 씩 띄엄띄엄 읽는다.
#    conv_fc 는 필터 블록 nfl 개의 입력 채널 kc 블록을 한 번에 읽는다(행 하나가 kc x 256 B 로 이어져 있음).
#    GEMM 은 uop 반복으로 채널을 돈다: 바깥 kc(입력 +T, 가중치 +1), 안쪽 nfl(누산 +T, 가중치 +kc), uop T 개.
#    같은 누산 칸을 다시 쓰기까지 nfl*T 번이 지나도록(>= 16) 고른다. 의존성 토큰 순서는 conv_kernel 과 같다.
#    두 벌이면 입력·가중치 SRAM 을 반씩 나눠 번갈아 쓰고, 빈 칸 토큰 2개로 시작해 다음 묶음을 미리 읽는다
#    (앞 묶음의 GEMM·ALU·저장과 겹친다).
FC = r'''
// ---- rt_patch.py: 1x1 Conv(= Linear) 전용 경로 (NESTC_VTA_FC=1) ----
struct FcGemmCtx { uint32_t T, nfl, kc, ib, wb; };
static int gemmop_fc(void *param, VTACommandHandle cmdh) {
  FcGemmCtx *c = (FcGemmCtx *)param;
  VTAUopLoopBegin(cmdh, c->kc, 0, c->T, 1);
  VTAUopLoopBegin(cmdh, c->nfl, c->T, 0, c->kc);
  for (uint32_t p = 0; p < c->T; p++) VTAUopPush(cmdh, 0, 0, p, c->ib + p, c->wb, 0, 0, 0);
  VTAUopLoopEnd(cmdh);
  VTAUopLoopEnd(cmdh);
  return 0;
}
static void **fc_uop(uint32_t idEVTA, uint32_t kind, uint32_t a, uint32_t b, uint32_t c) {
  static std::vector<std::pair<std::vector<uint32_t>, void **>> cache;
  std::vector<uint32_t> k = {idEVTA, kind, a, b, c};
  for (auto &e : cache) if (e.first == k) return e.second;
  void **h = new void *[2];
  h[0] = h[1] = nullptr;
  cache.push_back(std::make_pair(k, h));
  return h;
}
static int fc_mode() {
  static int m = -1;
  if (m < 0) { const char *e = getenv("NESTC_VTA_FC"); m = (e && *e) ? atoi(e) : 3; if (m < 0 || m > 3) m = 3; }
  return m;
}
static bool conv_fc(void *inp, void *wgt, void *bias, void *out, uint32_t C, uint32_t KN, uint32_t out_h, uint32_t out_w,
                    bool relu, bool doBias, uint8_t shift, VTACommandHandle cmd, uint32_t idEVTA, uint32_t nb) {
  const uint32_t ACC = 2048, INP = 2048 / nb, WGT = 1024 / nb;
  uint32_t T = out_h * out_w;
  if (C % 16 || KN % 16 || T == 0) return false;
  uint32_t CB = C / 16, FB = KN / 16, nfl = 0, kc = 0;
  for (uint32_t d = 16; d >= 1; d--) if (FB % d == 0 && d * (T + 1) <= ACC) { nfl = d; break; }
  if (!nfl || nfl * T < 16) return false;
  for (uint32_t d = CB; d >= 1; d--) if (CB % d == 0 && nfl * d <= WGT && d * T <= INP) { kc = d; break; }
  if (!kc) return false;
  uint32_t step = 0;
  for (uint32_t fg = 0; fg < FB / nfl; fg++) {
    ResetAcc reset; reset.base_ = 0; reset.size_ = nfl * T;
    VTAPushGEMMOp(cmd, fc_uop(idEVTA, 0, nfl * T, 0, 0), &reset_acc, &reset, 0);
    if (nb == 1 || fg == 0) for (uint32_t i = 0; i < nb; i++) VTADepPush(cmd, 2, 1);
    for (uint32_t cg = 0; cg < CB / kc; cg++, step++) {
      uint32_t ib = (step % nb) * INP, wb = (step % nb) * WGT;
      VTADepPop(cmd, 2, 1);
      VTALoadBuffer2D(cmd, inp, cg * kc * T, kc * T, 1, kc * T, 0, 0, 0, 0, ib, 2);
      VTALoadBuffer2D(cmd, wgt, fg * nfl * CB + cg * kc, kc, nfl, CB, 0, 0, 0, 0, wb, 1);
      VTADepPush(cmd, 1, 2);
      VTADepPop(cmd, 1, 2);
      FcGemmCtx g; g.T = T; g.nfl = nfl; g.kc = kc; g.ib = ib; g.wb = wb;
      VTAPushGEMMOp(cmd, fc_uop(idEVTA, 1, T, nfl, kc * 4096 + ib * 2 + (wb ? 1 : 0)), &gemmop_fc, &g, 0);
      VTADepPush(cmd, 2, 1);
    }
    if (nb == 1) VTADepPop(cmd, 2, 1);
    if (doBias) {
      uint32_t so = nfl * T;
      VTALoadBuffer2D(cmd, (int32_t *)bias, fg * nfl, nfl, 1, 16 * nfl, 0, 0, 0, 0, so, 3);
      AddContext a; a.dst_ = 0; a.size_ = T; a.src_ = so; a.iter_ = nfl;
      VTAPushALUOp(cmd, fc_uop(idEVTA, 2, T, nfl, so), &alu_add, &a, 0);
    }
    ShiftContext sh; sh.base_ = 0; sh.size_ = nfl * T; sh.shift_ = shift;
    VTAPushALUOp(cmd, fc_uop(idEVTA, 3, nfl * T, shift, 0), &alu_shr, &sh, 0);
    ResetAcc lo; lo.base_ = 0; lo.size_ = nfl * T;
    if (relu) VTAPushALUOp(cmd, fc_uop(idEVTA, 4, nfl * T, 0, 0), &alu_relu, &lo, 0);
    else VTAPushALUOp(cmd, fc_uop(idEVTA, 5, nfl * T, 0, 0), &alu_max, &lo, 0);
    ResetAcc hi; hi.base_ = 0; hi.size_ = nfl * T;
    VTAPushALUOp(cmd, fc_uop(idEVTA, 6, nfl * T, 0, 0), &alu_min, &hi, 0);
    VTADepPush(cmd, 2, 3);
    VTADepPop(cmd, 2, 3);
    for (uint32_t f = 0; f < nfl; f++)
      VTAStoreBuffer2D(cmd, f * T, 4, out, (fg * nfl + f) * T, out_w, out_h, out_w);
    VTADepPush(cmd, 3, 2);
    VTADepPop(cmd, 3, 2);
  }
  if (nb == 2) { VTADepPop(cmd, 2, 1); VTADepPop(cmd, 2, 1); }
  return true;
}

'''
sig = "int convolution_wo_tr(int8_t* input, int8_t *kernel, int32_t *bias, int8_t *output, int N, int H, int W, int C, int KN, int KH, int KW, int pad_size,"
rep(sig, FC + sig)
i = s.index(sig)
anchor = "  nTileH = out_h / sizeOutTileH + isRemainTileH;\n"
j = s.index(anchor, i) + len(anchor)
s = s[:j] + '''  if (fc_mode() && KH == 1 && KW == 1 && stride_size == 1 && pad_size == 0 && N == 1 && nTileH == 1 && nTileW == 1 &&
      conv_fc(input, kernel, bias, output, C, KN, out_h, out_w, doRelu, doBias, shift, vtaCmdH, idEVTA,
              fc_mode() == 3 ? (out_h * out_w > 1 ? 2 : 1) : fc_mode())) {
    VTASynchronize(vtaCmdH, 1 << 31);
    return 0;
  }
''' + s[j:]
open(dst, "w", encoding="utf-8", errors="surrogateescape", newline="").write(s)
print(f"rt_patch: 최소 타일 {mint}x{mint}, nFilterinLoop 상한에 bias 자리, 1x1 전용 경로(기본 켬, NESTC_VTA_FC=0 이면 끔)")
