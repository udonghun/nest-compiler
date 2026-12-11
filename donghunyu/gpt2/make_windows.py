"""서버 시뮬레이션(sim_float.py, sim_smooth.py)에 쓰는 창 번호를 만든다.

prep_vta.py 와 똑같은 방법으로 만든다(같은 시드).
  out/calib_ids.npy  보정 창 (calib_windows, 시드 1234)
  out/test_ids.npy   고정 문장(TEXT) 20창
  out/held_ids.npy   보정에 안 쓴 생성 문장 100창 (시드 999)

사용: GPT2_MODEL=gpt2-medium python make_windows.py --out out-medium
"""
import argparse, os
import numpy as np, torch
from transformers import GPT2LMHeadModel, GPT2TokenizerFast
from gpt2cfg import MODEL
from make_layers import calib_windows
from check_onnx import TEXT


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="out"); ap.add_argument("--seq", type=int, default=32)
    ap.add_argument("--calib", type=int, default=64); ap.add_argument("--ntest", type=int, default=20)
    ap.add_argument("--nheld", type=int, default=100)
    a = ap.parse_args(); S = a.seq
    os.makedirs(a.out, exist_ok=True)
    torch.manual_seed(0)
    hf = GPT2LMHeadModel.from_pretrained(MODEL, attn_implementation="eager").eval()
    tok = GPT2TokenizerFast.from_pretrained("gpt2")
    np.save(os.path.join(a.out, "calib_ids.npy"), np.array(calib_windows(S, a.calib, tok, hf)))
    ids_all = tok(TEXT)["input_ids"]
    step = max(1, (len(ids_all) - S) // max(1, a.ntest - 1))
    np.save(os.path.join(a.out, "test_ids.npy"), np.array([ids_all[i * step: i * step + S] for i in range(a.ntest)]))
    torch.manual_seed(999)
    held = []
    while len(held) < a.nheld:
        x = tok("The", return_tensors="pt")["input_ids"]
        with torch.no_grad():
            g = hf.generate(x, do_sample=True, top_k=40, max_length=S * 10, min_length=S * 10,
                            pad_token_id=tok.eos_token_id)[0].tolist()
        held += [g[i * S:(i + 1) * S] for i in range(10)]
    np.save(os.path.join(a.out, "held_ids.npy"), np.array(held[: a.nheld]))
    print("창 저장:", a.out, MODEL)


if __name__ == "__main__":
    main()
