#!/usr/bin/env python3
"""보드에서 문장을 넣으면 GPT-2 가 이어서 쓴다 (ZCU102 VTA).

표준 라이브러리만 쓴다(보드는 Python 3.6, regex 모듈 없음). GPT-2 BPE 토크나이저를
직접 구현했고, 서버에서 HF 토크나이저와 결과가 같은지 확인한다(--selftest).

  sudo python3 gpt2_chat.py "The meaning of life is" -n 30
  sudo python3 gpt2_chat.py                    # 대화형: 문장을 입력하면 이어 쓴다
  python3 gpt2_chat.py --tokenize "Hello"      # 토큰 번호만 출력

옵션: -n 생성 토큰 수(30), --topk 40, --temp 0.8, --seed 1234, --greedy
      --window  KV 캐시 실행기(gpt2_kv) 대신 예전 창 단위 실행기(gpt2_run, 최근 32토큰만 봄)를 쓴다
KV 캐시 실행기가 있으면 그것을 쓴다: 새 토큰마다 1토큰만 계산하고 문맥은 최대 1024토큰이다.
VTA 는 /dev/xlnk 를 쓰므로 실행기는 root 로 돈다. 생성 중 Ctrl+C 를 누르지 않는다
(VTA 가 열린 채 끊기면 CMA 가 반납되지 않아 보드를 재부팅해야 한다).
문장 하나를 생성할 때마다 끝에서 페이지 캐시를 비우고 CmaFree 를 보여 준다(손으로 청소할 필요 없음).
"""
import argparse, json, os, re, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
# GPT-2 의 정규식에서 \p{L} -> [^\W\d_], \p{N} -> \d 로 바꾼 것 (영어 문장에서는 같은 결과)
PAT = re.compile(r"""'s|'t|'re|'ve|'m|'ll|'d| ?[^\W\d_]+| ?\d+| ?(?:[^\s\w]|_)+|\s+(?!\S)|\s+""")


def bytes_to_unicode():
    bs = list(range(ord("!"), ord("~") + 1)) + list(range(ord("¡"), ord("¬") + 1)) + list(range(ord("®"), ord("ÿ") + 1))
    cs = bs[:]
    n = 0
    for b in range(256):
        if b not in bs:
            bs.append(b); cs.append(256 + n); n += 1
    return dict(zip(bs, [chr(c) for c in cs]))


class Tok:
    def __init__(self, d):
        self.enc = json.load(open(os.path.join(d, "vocab.json"), encoding="utf-8"))
        self.dec = {v: k for k, v in self.enc.items()}
        merges = open(os.path.join(d, "merges.txt"), encoding="utf-8").read().split("\n")[1:]
        self.rank = {tuple(m.split()): i for i, m in enumerate(merges) if m.strip()}
        self.b2u = bytes_to_unicode(); self.u2b = {v: k for k, v in self.b2u.items()}
        self.cache = {}

    def bpe(self, w):
        if w in self.cache:
            return self.cache[w]
        word = list(w)
        while len(word) > 1:
            pairs = [(self.rank.get((word[i], word[i + 1]), 1 << 30), i) for i in range(len(word) - 1)]
            r, i = min(pairs)
            if r == 1 << 30:
                break
            a, b = word[i], word[i + 1]
            new, j = [], 0
            while j < len(word):
                if j < len(word) - 1 and word[j] == a and word[j + 1] == b:
                    new.append(a + b); j += 2
                else:
                    new.append(word[j]); j += 1
            word = new
        self.cache[w] = word
        return word

    def encode(self, text):
        ids = []
        for piece in PAT.findall(text):
            u = "".join(self.b2u[b] for b in piece.encode("utf-8"))
            ids += [self.enc[t] for t in self.bpe(u)]
        return ids

    def decode(self, ids):
        return bytearray(self.u2b[c] for c in "".join(self.dec[i] for i in ids)).decode("utf-8", errors="replace")


def cma_free():
    for line in open("/proc/meminfo"):
        if line.startswith("CmaFree"):
            return int(line.split()[1])
    return -1


def clean_cma():
    """페이지 캐시를 비운다. 가중치 파일을 읽은 캐시가 CMA 영역을 차지해 CmaFree 가 바닥으로
    보이면 다음 VTA 실행(CI 포함)이 CMA 부족으로 멈추기 때문이다. 명령 하나가 끝날 때마다 부른다."""
    try:
        os.sync()
        with open("/proc/sys/vm/drop_caches", "w") as f:
            f.write("3\n")
    except PermissionError:  # root 가 아니면 sudo 로 (비밀번호를 묻지 않는 경우만)
        subprocess.call("sync; echo 3 | sudo -n tee /proc/sys/vm/drop_caches >/dev/null", shell=True)
    print("  [CMA 여유 %d kB, 페이지 캐시 비움]" % cma_free())


def use_kv(a):
    return not a.window and os.path.exists(os.path.join(HERE, "gpt2_kv")) and os.path.isdir(os.path.join(HERE, "layers1"))


def generate(tok, ids, a):
    try:
        return _generate(tok, ids, a)
    finally:
        clean_cma()


def _generate(tok, ids, a):
    # CMA 상주 한도: board-gpt2.sh 가 모델 폴더에 남긴 값을 쓴다 (medium 은 일부 층을 스트리밍)
    rf = os.path.join(HERE, "resident_mb")
    if "GPT2_RESIDENT_MB" not in os.environ and os.path.exists(rf):
        os.environ["GPT2_RESIDENT_MB"] = open(rf).read().strip()
    exe, lay = ("gpt2_run", "layers") if not use_kv(a) else ("gpt2_kv", "layers1")
    cmd = [os.path.join(HERE, exe), os.path.join(HERE, lay), os.path.join(HERE, "glue"), "--gen", str(a.n),
           "1" if a.greedy else str(a.topk), str(a.temp), str(a.seed)]
    p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
    p.stdin.write(" ".join(map(str, ids))); p.stdin.close()
    out, shown = list(ids), tok.decode(ids)
    sys.stdout.write(shown); sys.stdout.flush()
    for line in p.stdout:  # 토큰이 나오는 대로 보여 준다
        line = line.strip()
        if not line.isdigit():
            continue
        out.append(int(line))
        text = tok.decode(out)
        sys.stdout.write(text[len(shown):]); sys.stdout.flush(); shown = text
    err = p.stderr.read(); p.wait()
    print()
    info = [l for l in err.splitlines() if l.startswith(("적재", "생성"))]
    print("  [" + " / ".join(info) + "]" if info else "  [실행기 오류]\n" + err[-800:])
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("prompt", nargs="?"); ap.add_argument("-n", type=int, default=30)
    ap.add_argument("--topk", type=int, default=40); ap.add_argument("--temp", type=float, default=0.8)
    ap.add_argument("--seed", type=int, default=1234); ap.add_argument("--greedy", action="store_true")
    ap.add_argument("--tokenize"); ap.add_argument("--tokdir", default=os.path.join(HERE, "tokenizer"))
    ap.add_argument("--stdin", action="store_true", help="문장을 표준입력에서 읽는다 (웹 폼·CI 에서 따옴표 문제 없이)")
    ap.add_argument("--window", action="store_true", help="KV 캐시 없이 예전 창 단위 실행기를 쓴다 (비교용)")
    a = ap.parse_args()
    tok = Tok(a.tokdir)
    if a.tokenize is not None:
        print(" ".join(map(str, tok.encode(a.tokenize)))); return
    if a.stdin:
        a.prompt = sys.stdin.read().strip()
        if not a.prompt:
            print("입력 문장이 비어 있습니다."); return
        ids = tok.encode(a.prompt)
        lim = 1024 - a.n if use_kv(a) else 32
        if len(ids) > lim:
            print("  [입력 %d토큰 중 마지막 %d토큰만 봅니다]" % (len(ids), lim))
    if a.prompt:
        generate(tok, tok.encode(a.prompt), a); return
    print("문장을 입력하면 GPT-2 가 이어서 씁니다 (빈 줄이면 끝).")
    while True:
        try:
            s = input("> ")
        except EOFError:
            break
        if not s.strip():
            break
        generate(tok, tok.encode(s), a); a.seed += 1


if __name__ == "__main__":
    main()
