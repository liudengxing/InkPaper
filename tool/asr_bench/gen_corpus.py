#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
生成 §7.1 模型对测语料：edge-tts 合成 → ffmpeg 转 16kHz 单声道 PCM16 WAV。
输出到 corpus/ 目录，附 manifest.json（file / reference / lang / category / voice / durationMs）。
"""
import json
import os
import subprocess
import sys

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "corpus")
os.makedirs(OUT, exist_ok=True)

# (id, 参考文本, 语言, 类别, edge-tts voice)
CASES = [
    # ---- 中文：日期 ----
    ("zh_date_01", "会议定在二零二五年十二月二十日下午三点半。", "zh", "日期", "zh-CN-XiaoxiaoNeural"),
    ("zh_date_02", "请在三月十五号之前把材料交上来。", "zh", "日期", "zh-CN-YunxiNeural"),
    ("zh_date_03", "明天上午九点到十一点我都在办公室。", "zh", "日期", "zh-CN-XiaoxiaoNeural"),
    # ---- 中文：金额 ----
    ("zh_money_01", "这个项目预算是八十七万五千元。", "zh", "金额", "zh-CN-YunxiNeural"),
    ("zh_money_02", "一共花了三千二百六十块五毛。", "zh", "金额", "zh-CN-XiaoxiaoNeural"),
    ("zh_money_03", "月薪一万两千八百元，年终奖另算。", "zh", "金额", "zh-CN-YunjianNeural"),
    # ---- 中文：数字 ----
    ("zh_num_01", "订单编号是二零二五零八幺七零零三五。", "zh", "数字", "zh-CN-XiaoxiaoNeural"),
    ("zh_num_02", "这个零件公差正负零点零五毫米。", "zh", "数字", "zh-CN-YunxiNeural"),
    ("zh_num_03", "温度保持在三十六点五度左右。", "zh", "数字", "zh-CN-XiaoxiaoNeural"),
    # ---- 中文：技术名词 ----
    ("zh_tech_01", "我们用 Flutter 和 Dart 开发，后端是 PostgreSQL 数据库。", "zh", "技术名词", "zh-CN-YunxiNeural"),
    ("zh_tech_02", "把 Docker 容器部署到 Kubernetes 集群上。", "zh", "技术名词", "zh-CN-XiaoxiaoNeural"),
    ("zh_tech_03", "这段代码用了 WebSocket 做实时通信。", "zh", "技术名词", "zh-CN-YunjianNeural"),
    # ---- 中文：停顿 ----
    ("zh_pause_01", "今天……我想说的是，那个，我们先，先讨论一下预算的问题。", "zh", "停顿", "zh-CN-XiaoxiaoNeural"),
    ("zh_pause_02", "嗯，这个方案，我觉得，嗯，还需要再改改。", "zh", "停顿", "zh-CN-YunxiNeural"),
    # ---- 中文：重复句 ----
    ("zh_repeat_01", "好的好的，我知道了知道了，马上就去办。", "zh", "重复句", "zh-CN-XiaoxiaoNeural"),
    ("zh_repeat_02", "这个这个，我们再确认一下确认一下。", "zh", "重复句", "zh-CN-YunjianNeural"),
    # ---- 中文：短词 ----
    ("zh_short_01", "好的。", "zh", "短词", "zh-CN-XiaoxiaoNeural"),
    ("zh_short_02", "收到，谢谢。", "zh", "短词", "zh-CN-YunxiNeural"),
    ("zh_short_03", "明天见。", "zh", "短词", "zh-CN-XiaoxiaoNeural"),
    # ---- 中文：日常长句 ----
    ("zh_long_01", "今天下午我要去超市买点水果和蔬菜，顺便把快递取回来，晚上再给妈妈打个电话。", "zh", "长句", "zh-CN-XiaoxiaoNeural"),
    ("zh_long_02", "这个季度的销售目标已经完成了百分之八十五，接下来要重点跟进几个大客户的续约。", "zh", "长句", "zh-CN-YunxiNeural"),
    ("zh_long_03", "记得把明天的会议纪要整理好发到群里，另外提醒大家下周一开始执行新的考勤制度。", "zh", "长句", "zh-CN-YunjianNeural"),
    # ---- 粤语 ----
    ("yue_01", "今日下晝三點開會，記得帶埋份文件。", "yue", "粤语", "zh-HK-WanLungNeural"),
    ("yue_02", "呢個項目預算係八十七萬五千蚊。", "yue", "粤语", "zh-HK-HiuMaanNeural"),
    # ---- 英文 ----
    ("en_01", "The meeting is scheduled for three thirty tomorrow afternoon.", "en", "英文", "en-US-AriaNeural"),
    ("en_02", "Our quarterly revenue reached eight hundred seventy-five thousand dollars.", "en", "英文", "en-US-GuyNeural"),
    ("en_03", "Please deploy the Docker container to the Kubernetes cluster.", "en", "英文", "en-US-JennyNeural"),
    # ---- 日文 ----
    ("ja_01", "会議は明日の午後三時半からです。", "ja", "日文", "ja-JP-NanamiNeural"),
    ("ja_02", "予算は八十七万五千円です。", "ja", "日文", "ja-JP-KeitaNeural"),
    # ---- 韩文 ----
    ("ko_01", "회의는 내일 오후 세 시 삼십 분입니다.", "ko", "韩文", "ko-KR-SunHiNeural"),
    ("ko_02", "예산은 팔십칠만 오천 원입니다.", "ko", "韩文", "ko-KR-InJoonNeural"),
    # ---- 中英混合 ----
    ("mix_01", "这个 feature 下周上线，记得 update 一下文档。", "mix", "中英混合", "zh-CN-XiaoxiaoNeural"),
    ("mix_02", "把 API 的 timeout 改成三十秒。", "mix", "中英混合", "zh-CN-YunxiNeural"),
]

def synth(cid, text, voice):
    mp3 = os.path.join(OUT, cid + ".mp3")
    wav = os.path.join(OUT, cid + ".wav")
    # edge-tts 合成
    r = subprocess.run(
        ["edge-tts", "--voice", voice, "--text", text, "--write-media", mp3],
        capture_output=True, text=True,
    )
    if r.returncode != 0 or not os.path.exists(mp3):
        print(f"[FAIL tts] {cid}: {r.stderr[:200]}")
        return None
    # ffmpeg 转 16k 单声道 PCM16 WAV
    # 关键：-map_metadata -1 -fflags +bitexact 去掉 LIST/INFO 等附加块，
    # 保证输出是标准 44 字节头（data 块在偏移 36），与 App 的 extractPcm16 兼容。
    r2 = subprocess.run(
        ["ffmpeg", "-y", "-i", mp3, "-ar", "16000", "-ac", "1",
         "-acodec", "pcm_s16le", "-map_metadata", "-1", "-fflags", "+bitexact",
         wav],
        capture_output=True, text=True,
    )
    if r2.returncode != 0 or not os.path.exists(wav):
        print(f"[FAIL ffmpeg] {cid}: {r2.stderr[-300:]}")
        return None
    # 时长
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
    os.remove(mp3)
    return {"file": cid + ".wav", "reference": text, "lang": None,
            "category": None, "voice": voice, "durationMs": dur}

def main():
    manifest = []
    for cid, text, lang, cat, voice in CASES:
        print(f"合成 {cid} ...")
        item = synth(cid, text, voice)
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
