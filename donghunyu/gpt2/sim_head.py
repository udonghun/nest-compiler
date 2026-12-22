"""lm_head 2단계(int8 후보 K개 -> float 재계산)가 float head 와 같은 토큰을 고르는지 서버에서 확인한다.

실행기(gen_glue.py head_logits)와 같은 식: 가중치는 행마다 int8, 은닉값은 벡터마다 int16(LIM), int32 누산.
은닉값은 HF fp32 의 ln_f 출력(시험 20창 + 보류 100창, 모든 위치)을 쓴다. 창은 make_windows.py 가 만든다.

사용: GPT2_MODEL=gpt2-medium python sim_head.py --out out
"""
import argparse, os
import numpy as np, torch
from transformers import GPT2LMHeadModel
from gpt2cfg import MODEL, D

ap = argparse.ArgumentParser(); ap.add_argument("--out", default="out"); a = ap.parse_args()
hf = GPT2LMHeadModel.from_pretrained(MODEL, attn_implementation="eager").eval()
ids = np.concatenate([np.load(os.path.join(a.out, f)) for f in ("test_ids.npy", "held_ids.npy")])
W = hf.transformer.wte.weight.detach().numpy()
sc = np.abs(W).max(1) / 127.0
Q = np.rint(W / sc[:, None]).astype(np.int8).astype(np.float64)
LIM = min(16383, int(2147483647.0 / (127.0 * D)))
KS = (64, 128, 256, 512, 1024, 2048)
n = i8 = end = endn = 0; top1 = {k: 0 for k in KS}; top40 = {k: 0 for k in KS}; worst = 0; hmax = np.zeros(D)
for w in ids:
    with torch.no_grad():
        h = hf.transformer(torch.tensor(w[None].astype(np.int64))).last_hidden_state[0].numpy()
    hmax = np.maximum(hmax, np.abs(h).max(0))
    f = h @ W.T
    sh = np.abs(h).max(1) / LIM
    q = np.rint(h / sh[:, None]).astype(np.float64)
    e = (q @ Q.T) * sc[None, :] * sh[:, None]
    for p in range(len(h)):
        best = f[p].argmax(); t40 = np.argpartition(-f[p], 40)[:40]
        rank = lambda k: int((e[p] > e[p][k]).sum())
        rb = rank(best); r40 = max(rank(k) for k in t40)
        n += 1; i8 += rb == 0; worst = max(worst, r40)
        if p == len(h) - 1: endn += 1; end += rb == 0
        for k in KS:
            top1[k] += rb < k; top40[k] += r40 < k
print(f"{MODEL}: {n}위치, |h| 큰 차원 {[(int(i), round(float(hmax[i]), 1)) for i in np.argsort(-hmax)[:4]]}")
print(f"int8 만: 다음 토큰 일치 {i8}/{n} ({100*i8/n:.1f} %), 창 끝 {end}/{endn}")
for k in KS:
    print(f"후보 {k:5d}: float 1등 포함 {top1[k]}/{n}, float 상위 40개 전부 포함 {top40[k]}/{n}")
print(f"상위 40개의 int8 순위 최댓값 {worst}")
