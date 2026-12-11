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
open(dst, "w", encoding="utf-8", errors="surrogateescape", newline="").write(s)
print(f"rt_patch: 최소 타일 {mint}x{mint}, nFilterinLoop 상한에 bias 자리")
