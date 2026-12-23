#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
§7.1 对测评分：读 asr_bench_result.json，算 CER(中文按字)/WER(英文按词)，
按语言/类别汇总，输出 markdown 报告。
"""
import json
import os
import re
import sys
import unicodedata


def norm_zh(s):
    """中文规范化：去标点/空白，只留汉字+字母+数字；全角转半角。"""
    s = unicodedata.normalize("NFKC", s or "")
    s = re.sub(r"[^\u4e00-\u9fffA-Za-z0-9]", "", s)
    return s.lower()


def norm_en(s):
    """英文规范化：小写，去标点，按空白分词。"""
    s = unicodedata.normalize("NFKC", s or "").lower()
    s = re.sub(r"[^a-z0-9\s]", " ", s)
    return [w for w in s.split() if w]


def edit_distance(a, b):
    """Levenshtein 距离（a=ref 序列, b=hyp 序列）。"""
    la, lb = len(a), len(b)
    if la == 0:
        return lb
    if lb == 0:
        return la
    prev = list(range(lb + 1))
    for i in range(1, la + 1):
        cur = [i] + [0] * lb
        for j in range(1, lb + 1):
            cost = 0 if a[i - 1] == b[j - 1] else 1
            cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
        prev = cur
    return prev[lb]


def cer(ref, hyp):
    r = list(norm_zh(ref))
    h = list(norm_zh(hyp))
    if not r:
        return 0.0 if not h else 1.0
    return edit_distance(r, h) / len(r)


def wer(ref, hyp):
    r = norm_en(ref)
    h = norm_en(hyp)
    if not r:
        return 0.0 if not h else 1.0
    return edit_distance(r, h) / len(r)


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else "asr_bench_result.json"
    with open(path, encoding="utf-8") as f:
        results = json.load(f)

    rows = []
    for r in results:
        lang = r.get("lang") or "zh"
        ref, hyp = r.get("reference", ""), r.get("hypothesis", "")
        if lang in ("en",):
            err = wer(ref, hyp)
            metric = "WER"
        elif lang in ("ja", "ko"):
            # 日韩按字符 CER（无分词）
            err = cer(ref, hyp)
            metric = "CER"
        else:
            err = cer(ref, hyp)
            metric = "CER"
        rows.append({**r, "err": err, "metric": metric})

    # 按语言汇总
    by_lang = {}
    for r in rows:
        by_lang.setdefault(r["lang"], []).append(r)

    lines = ["# §7.1 模型对测报告", ""]
    lines.append(f"共 {len(rows)} 条语料。")
    lines.append("")
    lines.append("## 按语言汇总")
    lines.append("")
    lines.append("| 语言 | 条数 | 平均错误率 | 指标 |")
    lines.append("| --- | --- | --- | --- |")
    for lang, rs in sorted(by_lang.items()):
        avg = sum(x["err"] for x in rs) / len(rs)
        metric = rs[0]["metric"]
        lines.append(f"| {lang} | {len(rs)} | {avg*100:.1f}% | {metric} |")
    lines.append("")

    # 中文按类别
    zh = [r for r in rows if r["lang"] == "zh"]
    if zh:
        by_cat = {}
        for r in zh:
            by_cat.setdefault(r["category"], []).append(r)
        lines.append("## 中文按类别")
        lines.append("")
        lines.append("| 类别 | 条数 | 平均 CER |")
        lines.append("| --- | --- | --- |")
        for cat, rs in sorted(by_cat.items()):
            avg = sum(x["err"] for x in rs) / len(rs)
            lines.append(f"| {cat} | {len(rs)} | {avg*100:.1f}% |")
        lines.append("")

    # RTF（仅统计有 decodeMs/audioMs 的）
    rtfs = [r["rtf"] for r in rows if r.get("rtf")]
    if rtfs:
        rtfs_sorted = sorted(rtfs)
        med = rtfs_sorted[len(rtfs_sorted) // 2]
        p95 = rtfs_sorted[min(len(rtfs_sorted) - 1, int(len(rtfs_sorted) * 0.95))]
        lines.append("## 性能（RTF = 解码耗时 / 音频时长）")
        lines.append("")
        lines.append(f"- 中位数 RTF: {med:.3f}")
        lines.append(f"- P95 RTF: {p95:.3f}")
        lines.append("")

    # 明细
    lines.append("## 逐条明细")
    lines.append("")
    lines.append("| 文件 | 类别 | 参考 | 识别 | 错误率 |")
    lines.append("| --- | --- | --- | --- | --- |")
    for r in rows:
        ref = r.get("reference", "").replace("|", "\\|")
        hyp = r.get("hypothesis", "").replace("|", "\\|")
        lines.append(
            f"| {r['file']} | {r.get('category','')} | {ref} | {hyp} | "
            f"{r['err']*100:.1f}% |"
        )
    lines.append("")

    report = "\n".join(lines)
    out = os.path.join(os.path.dirname(os.path.abspath(path)), "asr_bench_report.md")
    with open(out, "w", encoding="utf-8") as f:
        f.write(report)
    print(report)
    print(f"\n报告已写 {out}")


if __name__ == "__main__":
    main()
