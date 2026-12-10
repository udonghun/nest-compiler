"""GPT-2 VTA 실행에 필요한 파일을 모두 만든다 (docs/16 의 R1-R5, R8).

  out/layers/<층>.onnx, .stats.npz, list.txt  Linear 48개(블록당 qkv, proj, fc, fc2)를 1x1 Conv 로.
                                              R8 채널별 스케일 이동을 적용한 가중치다.
  out/glue/glue.bin   LayerNorm 파라미터 (블록마다 ln1 g,b, ln2 g,b / 끝에 ln_f g,b)
  out/glue/st.bin     층마다 입력 스케일 s[K], 출력 스케일 t[N] (실행기가 x/s, y*t 를 한다)
  out/glue/head.bin   lm_head(= wte) float [50257,768]. head 는 CPU float 로 계산한다
  out/inputs/x_NN.bin, ref_NN.npy   시험 창 입력(임베딩 합)과 HF 기준 logits

R8: x' = x/s, W' = W*s/t, b' = b/t, y = y'*t
    s_k = max|x_k|^a / max|W_:k|^(1-a),  t_n = ((max|y_n|/중앙값)^c)^(1-d) * (행 최대/중앙값)^d

사용: python prep_vta.py --out out [--seq 32 --calib 64 --a 0.8 --c 1.0 --d 0.5]
"""
import argparse, os
import numpy as np, torch
from transformers import GPT2LMHeadModel, GPT2TokenizerFast
from export_gpt2 import GPT2Nest
from make_layers import layer_onnx, layers_of, calib_windows
from sim_smooth import forward, Rec
from check_onnx import TEXT

NL, D = 12, 768


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="out"); ap.add_argument("--seq", type=int, default=32)
    ap.add_argument("--calib", type=int, default=64); ap.add_argument("--ntest", type=int, default=20)
    ap.add_argument("--a", type=float, default=0.8); ap.add_argument("--c", type=float, default=1.0)
    ap.add_argument("--d", type=float, default=0.5)
    a = ap.parse_args()
    S = a.seq
    for sub in ("layers", "glue", "inputs"):
        os.makedirs(os.path.join(a.out, sub), exist_ok=True)

    torch.manual_seed(0)
    hf = GPT2LMHeadModel.from_pretrained("gpt2", attn_implementation="eager").eval()
    tok = GPT2TokenizerFast.from_pretrained("gpt2")
    m = GPT2Nest(hf, S).eval(); tr = hf.transformer
    L = {n: (W.detach(), b.detach()) for n, W, b in layers_of(m)}
    names = [f"l{i}_{k}" for i in range(NL) for k in ("qkv", "proj", "fc", "fc2")]
    emb = lambda w: tr.wte.weight[w].detach() + tr.wpe.weight[:S].detach()

    # 보정: 층마다 입력/출력 채널별 최대 절댓값
    cal = calib_windows(S, a.calib, tok, hf)
    R = {n: Rec(*L[n]) for n in L}
    with torch.no_grad():
        for w in cal:
            forward(m, R, emb(w))

    st = []
    with open(os.path.join(a.out, "layers", "list.txt"), "w") as f:
        f.write("\n".join(names) + "\n")
    for n in names:
        W, b = L[n]
        xa, ya = R[n].xa.clamp(min=1e-5), R[n].ya.clamp(min=1e-5)
        wa = W.abs().amax(0).clamp(min=1e-5)
        s = (xa ** a.a / wa ** (1 - a.a)).clamp(min=1e-3)
        t = (ya / ya.median()).clamp(min=1.0) ** a.c
        rw = (W * s[None, :]).abs().amax(1).clamp(min=1e-5)
        t = t ** (1 - a.d) * (rw / rw.median()) ** a.d
        Wp, bp = W * s[None, :] / t[:, None], b / t
        xr, yr = float((xa / s).max()), float((ya / t).max())
        import onnx
        onnx.save(layer_onnx(n, Wp.numpy(), bp.numpy(), S), os.path.join(a.out, "layers", n + ".onnx"))
        ones = np.ones(10, np.int64)
        np.savez(os.path.join(a.out, "layers", n + ".stats.npz"), xmin=-xr, xmax=xr, ymin=-yr, ymax=yr,
                 xhist=ones, yhist=ones, wmin=Wp.min().item(), wmax=Wp.max().item(),
                 bmin=bp.min().item(), bmax=bp.max().item(), xabs999=xr, yabs999=yr)
        st += [s.numpy(), t.numpy()]
        print(f"{n:9s} x' {xr:7.2f}  y' {yr:7.2f}  W' [{Wp.min().item():6.2f},{Wp.max().item():6.2f}]")
    np.concatenate(st).astype(np.float32).tofile(os.path.join(a.out, "glue", "st.bin"))

    P = []
    for blk in tr.h:
        P += [blk.ln_1.weight, blk.ln_1.bias, blk.ln_2.weight, blk.ln_2.bias]
    P += [tr.ln_f.weight, tr.ln_f.bias]
    np.concatenate([p.detach().numpy() for p in P]).astype(np.float32).tofile(os.path.join(a.out, "glue", "glue.bin"))
    tr.wte.weight.detach().numpy().astype(np.float32).tofile(os.path.join(a.out, "glue", "head.bin"))

    ids_all = tok(TEXT)["input_ids"]
    step = max(1, (len(ids_all) - S) // max(1, a.ntest - 1))
    for i in range(a.ntest):
        w = ids_all[i * step: i * step + S]
        emb(w).numpy().astype(np.float32).tofile(os.path.join(a.out, "inputs", f"x_{i:02d}.bin"))
        with torch.no_grad():
            np.save(os.path.join(a.out, "inputs", f"ref_{i:02d}.npy"), hf(torch.tensor([w])).logits[0, -1].numpy())
    print("준비 끝:", a.out)


if __name__ == "__main__":
    main()
