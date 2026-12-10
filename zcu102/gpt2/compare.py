"""번들 출력(.logits)과 HF 기준 비교. 사용: compare.py <inputs 폴더> [허용오차]"""
import glob, sys, numpy as np
d = sys.argv[1]; tol = float(sys.argv[2]) if len(sys.argv) > 2 else 1e-3
worst, same, n = 0.0, 0, 0
for f in sorted(glob.glob(f"{d}/x_*.bin.logits")):
    i = f.split("x_")[1][:2]
    got = np.fromfile(f, np.float32); ref = np.load(f"{d}/ref_{i}.npy")
    e = float(np.abs(got - ref).max()); worst = max(worst, e); same += got.argmax() == ref.argmax(); n += 1
print(f"[결과] {n}개, 최대오차 {worst:.3e}, top-1 일치 {same}/{n}", "PASS" if n and same == n and worst <= tol else "FAIL")
