"""모델 크기 설정. 환경변수 GPT2_MODEL 로 고른다 (기본 gpt2 = small).

  GPT2_MODEL=gpt2          small   124M  블록 12, 폭 768,  헤드 12
  GPT2_MODEL=gpt2-medium   medium  355M  블록 24, 폭 1024, 헤드 16

헤드 폭(HD)은 둘 다 64 이고 어휘(50257)·위치(1024)·토크나이저도 같다.
"""
import os

MODEL = os.environ.get("GPT2_MODEL", "gpt2")
SPECS = {"gpt2": (12, 768, 12), "gpt2-medium": (24, 1024, 16), "gpt2-large": (36, 1280, 20)}
if MODEL not in SPECS:
    raise SystemExit(f"GPT2_MODEL={MODEL!r} 는 모른다. 가능: {', '.join(SPECS)}")
NL, D, H = SPECS[MODEL]
HD = D // H
