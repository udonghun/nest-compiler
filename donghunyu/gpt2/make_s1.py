"""KV 캐시 실행기(gpt2_kv)용으로 층 ONNX 를 입력 1토큰(S=1)짜리로 바꿔 쓴다.

prep_vta.py 가 만든 out/layers/<층>.onnx (x[32,K] -> y[32,N]) 의 모양 상수만 [1,K] -> [1,N] 으로 고친다.
가중치·R8 스케일·보정 통계(.stats.npz)는 그대로 쓴다. 1x1 Conv 는 행마다 따로 계산되고 양자화
범위도 같으므로, 한 행의 int8 결과는 S=32 번들과 같아야 한다.

사용: python make_s1.py --out out      -> out/layers1/<층>.onnx, .stats.npz, list.txt, float.txt
"""
import argparse, os, shutil
import numpy as np
import onnx
from onnx import numpy_helper


def to_s1(m):
    g = m.graph
    for i, t in enumerate(g.initializer):
        if t.name.endswith("_s4"):
            a = numpy_helper.to_array(t).copy(); a[2] = 1
            g.initializer[i].CopyFrom(numpy_helper.from_array(a.astype(np.int64), t.name))
        elif t.name.endswith("_s2"):
            a = numpy_helper.to_array(t).copy(); a[0] = 1
            g.initializer[i].CopyFrom(numpy_helper.from_array(a.astype(np.int64), t.name))
    g.input[0].type.tensor_type.shape.dim[0].dim_value = 1
    g.output[0].type.tensor_type.shape.dim[0].dim_value = 1
    onnx.checker.check_model(m)
    return m


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="out")
    a = ap.parse_args()
    src, dst = os.path.join(a.out, "layers"), os.path.join(a.out, "layers1")
    os.makedirs(dst, exist_ok=True)
    names = open(os.path.join(src, "list.txt")).read().split()
    for n in names:
        onnx.save(to_s1(onnx.load(os.path.join(src, n + ".onnx"))), os.path.join(dst, n + ".onnx"))
        shutil.copy(os.path.join(src, n + ".stats.npz"), dst)
    for f in ("list.txt", "float.txt"):
        if os.path.exists(os.path.join(src, f)):
            shutil.copy(os.path.join(src, f), dst)
    print("ok", dst, len(names), "층 (S=1)")


if __name__ == "__main__":
    main()
