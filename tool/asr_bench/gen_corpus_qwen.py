#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
用本机 Qwen3-TTS（音色克隆）生成一小批对测语料，交叉验证 edge-tts 结果。
输出到 corpus_qwen/，16kHz 单声道 PCM16 WAV + manifest.json（与 gen_corpus 同格式）。
"""
import json
import os
import subprocess
import sys

TTS_DIR = r"F:\VibeCoding Video\projects\inkpaper-promo\tts"
PY = r"F:\Codex\Chat\2026-12-14\happywan\work\qt\venv\Scripts\python.exe"
REF = os.path.join(TTS_DIR, "ref_known.wav")
REF_TEXT = "今天天气很好，我们一起去公园散步吧。"

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "corpus_qwen")
os.makedirs(OUT, exist_ok=True)

# 挑 8 条覆盖各类别（与 edge-tts 语料同文本，便于对照）
CASES = [
    ("q_date", "会议定在二零二五年十二月二十日下午三点半。", "zh", "日期"),
    ("q_money", "这个项目预算是八十七万五千元。", "zh", "金额"),
    ("q_num", "温度保持在三十六点五度左右。", "zh", "数字"),
    ("q_tech", "这段代码用了 WebSocket 做实时通信。", "zh", "技术名词"),
    ("q_pause", "嗯，这个方案，我觉得，嗯，还需要再改改。", "zh", "停顿"),
    ("q_short", "收到，谢谢。", "zh", "短词"),
    ("q_long", "今天下午我要去超市买点水果和蔬菜，顺便把快递取回来，晚上再给妈妈打个电话。", "zh", "长句"),
    ("q_mix", "把 API 的 timeout 改成三十秒。", "zh", "中英混合"),
]


def gen(cid, text):
    raw = os.path.join(OUT, cid + "_raw.wav")
    wav = os.path.join(OUT, cid + ".wav")
    r = subprocess.run(
        [PY, "qwen_tts_gen.py", "--text", text, "--ref", REF,
         "--reftext", REF_TEXT, "--out", raw, "--lang", "Chinese",
         "--maxtok", "300", "--dtype", "float32"],
        cwd=TTS_DIR, capture_output=True, text=True,
    )
    if r.returncode != 0 or not os.path.exists(raw):
        print(f"[FAIL qwen] {cid}: {r.stderr[-300:]}")
        return None
    # 转 16k 单声道 PCM16，标准 44 字节头
    r2 = subprocess.run(
        ["ffmpeg", "-y", "-i", raw, "-ar", "16000", "-ac", "1",
         "-acodec", "pcm_s16le", "-map_metadata", "-1", "-fflags", "+bitexact",
         wav],
        capture_output=True, text=True,
    )
    if r2.returncode != 0 or not os.path.exists(wav):
        print(f"[FAIL ffmpeg] {cid}: {r2.stderr[-300:]}")
        return None
    dur = 0
    try:
        p = subprocess.run(
            ["ffprobe", "-v", "error", "-show_entries", "format=duration",
             "-of", "default=noprint_wrappers=1:nokey=1", wav],
            capture_output=True, text=True,
        )
        dur = int(float(p.stdout.strip()) * 1000)
    except Exception:
        pass
    os.remove(raw)
    return {"file": cid + ".wav", "reference": text, "lang": None,
            "category": None, "voice": "qwen3-tts-clone", "durationMs": dur}


def main():
    manifest = []
    for cid, text, lang, cat in CASES:
        print(f"Qwen3-TTS 合成 {cid} ...", flush=True)
        item = gen(cid, text)
        if item is None:
            continue
        item["lang"] = lang
        item["category"] = cat
        manifest.append(item)
    with open(os.path.join(OUT, "manifest.json"), "w", encoding="utf-8") as f:
        json.dump(manifest, f, ensure_ascii=False, indent=2)
    print(f"\n完成：{len(manifest)}/{len(CASES)} 条 → {OUT}")


if __name__ == "__main__":
    main()
