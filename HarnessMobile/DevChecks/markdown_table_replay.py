#!/usr/bin/env python3
"""Markdown 管道表格列宽 / 行高纯逻辑回放（无 Xcode 环境验证布局推演）。

镜像 HarnessMobile/MarkdownView.swift 的 HMMarkdownTableLayout.columnWidths + HMMarkdownTableBlockView
的确定性布局：先按全表单行固有宽定列宽（40..220pt），Text 在确定列宽内换行，行高 = 行内最高单元格
的自然高度，行距 10pt、列距 20pt；同时对照旧 Grid 行为（行高按单行计 → 折行文字与下一行叠印）。
并静态核对 MarkdownView.swift 的表格渲染不变量与行数硬上限。
"""
from __future__ import annotations

import math
import os
import re

TABLE_FONT_SIZE = 15.0
COLUMN_SPACING = 20.0
ROW_SPACING = 10.0
CELL_MAX_WIDTH = 220.0
CELL_MIN_WIDTH = 40.0
RULE_INSET = 6.0
CARD_PADDING = 12.0
CODE_LINE_SPACING = 3.0
TABLE_RULE_HEIGHT = 0.5
VIEWPORT = 350.0  # 卡片可用宽度近似（iPhone 纵向气泡内）
MAX_FILE_LINES = 1200


# ---------- 字体宽度模型（近似 UIFont.systemFont；只用于一致性推演） ----------

def char_width(ch: str, font_size: float, code: bool = False) -> float:
    if ch == "\n":
        return 0.0
    if ord(ch) >= 0x2E80:  # CJK / 全角
        return font_size
    if code:  # 等宽：0.6em
        return 0.6 * font_size
    if ch == " ":
        return 0.28 * font_size
    if ch in ".,:;'!|":
        return 0.30 * font_size
    if ch.isupper():
        return 0.64 * font_size
    return 0.56 * font_size


def plain(text: str) -> str:
    """去掉行内 Markdown 标记（**bold** / `code`）后的可见文本。"""
    out: list[str] = []
    i = 0
    while i < len(text):
        if text[i] == "`":
            j = text.find("`", i + 1)
            if j > i:
                out.append(text[i + 1:j])
                i = j + 1
                continue
        if text.startswith("**", i):
            j = text.find("**", i + 2)
            if j > i + 2:
                out.append(text[i + 2:j])
                i = j + 2
                continue
        out.append(text[i])
        i += 1
    return "".join(out)


def measure(text: str, font_size: float, header: bool = False) -> float:
    """单行固有宽：行内代码按 0.92× 等宽、粗体按加粗增宽（镜像 Swift measure 的行内语义）。"""
    base = 1.05 if header else 1.0
    width = 0.0
    i = 0
    while i < len(text):
        if text[i] == "`":
            j = text.find("`", i + 1)
            if j > i:
                code_size = max(11.0, font_size * 0.92)
                width += sum(char_width(c, code_size, code=True) for c in text[i + 1:j])
                i = j + 1
                continue
        if text.startswith("**", i):
            j = text.find("**", i + 2)
            if j > i + 2:
                width += sum(char_width(c, font_size * base * 1.05, code=False) for c in text[i + 2:j])
                i = j + 2
                continue
        width += char_width(text[i], font_size, code=False) * base
        i += 1
    return width


def column_widths(header: list[str], rows: list[list[str]], font_size: float,
                  max_width: float = CELL_MAX_WIDTH, min_width: float = CELL_MIN_WIDTH) -> list[float]:
    """镜像 HMMarkdownTableLayout.columnWidths。"""
    columns = max(len(header), max((len(r) for r in rows), default=0))
    if columns == 0:
        return []
    widths = [min_width] * columns
    for column in range(columns):
        widest = 0.0
        if column < len(header):
            widest = max(widest, measure(header[column], font_size, header=True))
        for row in rows:
            if column < len(row):
                widest = max(widest, measure(row[column], font_size, header=False))
        widths[column] = min(max_width, max(min_width, math.ceil(widest)))
    return widths


def tokens(s: str) -> list[str]:
    toks: list[str] = []
    buf = ""
    for ch in s:
        if ch == " ":
            if buf:
                toks.append(buf)
                buf = ""
            toks.append(" ")
        elif ord(ch) >= 0x2E80:
            if buf:
                toks.append(buf)
                buf = ""
            toks.append(ch)
        else:
            buf += ch
    if buf:
        toks.append(buf)
    return toks


def wrap_lines(text: str, width: float, font_size: float) -> int:
    """按列宽折行：CJK 逐字可断，英文/URL 整词优先、超宽时退化为逐字断词。"""
    s = plain(text)
    if not s:
        return 0
    lines = 1
    cur = 0.0
    for tok in tokens(s):
        tw = sum(char_width(c, font_size) for c in tok)
        if tok == " ":
            if cur + tw <= width:
                cur += tw
            continue
        if cur + tw <= width:
            cur += tw
        elif tw <= width:
            lines += 1
            cur = tw
        else:
            for c in tok:
                cw = char_width(c, font_size)
                if cur + cw <= width:
                    cur += cw
                else:
                    lines += 1
                    cur = cw
    return lines


def layout(header: list[str], rows: list[list[str]], scale: float = 1.0) -> dict:
    """确定性布局：行高 = 行内最高单元格按确定列宽折行后的自然高度 + 规则留白。"""
    font_size = TABLE_FONT_SIZE * scale
    widths = column_widths(header, rows, font_size)
    columns = len(widths)
    table_width = sum(widths) + COLUMN_SPACING * max(0, columns - 1)
    line_height = font_size * 1.2  # 系统字体行高 ≈ 1.2em
    line_spacing = CODE_LINE_SPACING * scale
    y = 0.0
    out_rows: list[dict] = []
    raw_max: list[float] = []
    for column in range(columns):
        widest = 0.0
        if column < len(header):
            widest = max(widest, measure(header[column], font_size, header=True))
        for row in rows:
            if column < len(row):
                widest = max(widest, measure(row[column], font_size, header=False))
        raw_max.append(widest)
    all_rows = [(header, True, True)] + [(r, False, i < len(rows) - 1) for i, r in enumerate(rows)]
    for cells, is_header, shows_rule in all_rows:
        lines: list[int] = []
        heights: list[float] = []
        for column in range(columns):
            text = cells[column] if column < len(cells) else ""
            n = wrap_lines(text, widths[column], font_size)
            lines.append(n)
            heights.append(0.0 if n == 0 else n * line_height + (n - 1) * line_spacing)
        row_height = max(heights) if heights else 0.0
        padded = row_height + (RULE_INSET if shows_rule else 0.0)
        out_rows.append({
            "y": y, "height": row_height, "padded": padded, "text_bottom": y + row_height,
            "rule": shows_rule, "lines": lines, "cell_heights": heights, "is_header": is_header,
        })
        y += padded + ROW_SPACING
    content_width = table_width + 2 * CARD_PADDING
    return {"widths": widths, "table_width": table_width, "content_width": content_width,
            "scrolls": content_width > VIEWPORT, "rows": out_rows, "row_gap": ROW_SPACING,
            "col_gap": COLUMN_SPACING, "font_size": font_size, "raw_max": raw_max}


def assert_no_overlap(lay: dict, label: str) -> None:
    rows = lay["rows"]
    cols = len(lay["widths"])
    for r in rows:
        assert len(r["lines"]) == cols, f"{label}: 列数不一致"
        assert abs(r["height"] - max(r["cell_heights"])) < 1e-9, f"{label}: 行高 != 最高单元格高度"
        for column, width in enumerate(lay["widths"]):
            assert CELL_MIN_WIDTH <= width <= CELL_MAX_WIDTH, f"{label}: 列宽越界 {width}"
            expected = min(CELL_MAX_WIDTH, max(CELL_MIN_WIDTH, math.ceil(lay["raw_max"][column])))
            assert width == expected, f"{label}: 列宽应取单行固有宽并收敛到 [40,220]，期望 {expected} 实际 {width}"
    for a, b in zip(rows, rows[1:]):
        assert abs(b["y"] - (a["y"] + a["padded"] + ROW_SPACING)) < 1e-9, f"{label}: 行距不是 {ROW_SPACING}"
        assert b["y"] - a["text_bottom"] >= ROW_SPACING - 1e-9, \
            f"{label}: 下一行顶部 {b['y']} 早于上一行文字底 {a['text_bottom']}"
def buggy_grid_overlap(header: list[str], rows: list[list[str]], scale: float = 1.0) -> float:
    """旧行为对照：行高按单行（未按最终列宽重排）计算，文本却按列宽折行绘制 → 返回最大叠印量。"""
    font_size = TABLE_FONT_SIZE * scale
    widths = column_widths(header, rows, font_size)
    single_line = font_size * 1.2
    line_spacing = CODE_LINE_SPACING * scale
    max_overlap = 0.0
    for row in rows:
        text_needs = 0.0
        for column, text in enumerate(row):
            n = wrap_lines(text, widths[column], font_size)
            if n > 1:
                text_needs = max(text_needs, n * single_line + (n - 1) * line_spacing)
        if text_needs > 0:
            pitch = single_line + RULE_INSET + ROW_SPACING
            max_overlap = max(max_overlap, text_needs - pitch)
    return max_overlap


def cache_key(header: list[str], rows: list[list[str]], font_size: float, max_width: float = CELL_MAX_WIDTH) -> str:
    """镜像 HMMarkdownTableWidthCache.widths 的键构造（带数量与 UTF-8 长度前缀）。"""
    parts = ["t1", str(float(font_size).hex()), str(float(max_width).hex()), f"h{len(header)}"]
    parts += [f"c{len(s.encode('utf-8'))}:{s}" for s in header]
    for row in rows:
        parts.append(f"r{len(row)}")
        parts += [f"c{len(s.encode('utf-8'))}:{s}" for s in row]
    return "|".join(parts)


# ---------- 测试 ----------

def main() -> None:
    # 1) 截图同款 2 列表格：右列长文本折行成多行，行高 = 最高单元格，无重叠
    header = ["项", "值"]
    rows = [
        ["最新构建", "build 122 `be4b239` 已推送到 origin/main，CI #122 排队中，等待 macOS runner 分配后自动重试"],
        ["CI", "静态审查 PASS 171 Swift；三套 replay + Node 10/10 全绿，等待真机编译流水线"],
        ["M1 大文件拆分", "MarkdownView 表格渲染改为确定性列布局：先算列宽再折行，行高由最高单元格撑开"],
        ["真机验收", "build 121/122 首条消息卡片表格：右列折成 3–6 行后行高没跟着变高，相邻行文字上下叠印无法阅读"],
        ["后台任务", "scroll123-ds 只改滚动相关；markdown123-ds 只改 MarkdownView 表格路径与 DevChecks replay"],
    ]
    lay = layout(header, rows, 1.0)
    assert lay["col_gap"] == 20.0 and lay["row_gap"] == 10.0
    assert lay["widths"][1] == 220.0, f"右列应封顶 220，实际 {lay['widths'][1]}"
    assert CELL_MIN_WIDTH <= lay["widths"][0] < 220.0
    for r in lay["rows"][1:]:
        assert r["lines"][1] >= 2, f"右列应折成多行: {r['lines']}"
        assert r["height"] == r["cell_heights"][1], "行高应等于右列（最高）单元格高度"
    assert max(r["lines"][1] for r in lay["rows"][1:]) >= 3, "至少有一行右列折成 3 行以上"
    assert lay["scrolls"], "总宽超视口应可横向滚动"
    assert_no_overlap(lay, "screenshot-like")
    print(f"PASS screenshot-like 2-col table: widths={lay['widths']}, right lines={[r['lines'][1] for r in lay['rows'][1:]]}, "
          f"row heights={[r['height'] for r in lay['rows']]}, contentWidth={lay['content_width']:.0f} scrolls={lay['scrolls']}")

    # 2) 旧 Grid 行为对照：单行行高 + 折行文本必然叠印；新布局无叠印
    overlap = buggy_grid_overlap(header, rows, 1.0)
    assert overlap > 0, "旧行为应在截图同款表格上出现叠印"
    print(f"PASS old single-line-height model overlaps by up to {overlap:.1f}pt; fixed layout rows never overlap")

    # 3) 列数：1 列 / 3 列 / 6 列；行数不齐时缺列按空字符串补齐；超宽则横向滚动
    one = layout(["值"], [["一行很长的值需要换行显示，不能截断省略，也不能叠到下一行"]], 1.0)
    assert len(one["widths"]) == 1 and one["widths"][0] == 220.0 and not one["scrolls"]
    assert one["rows"][1]["lines"][0] >= 2
    assert_no_overlap(one, "one-col")
    three = layout(["项", "状态", "备注"], [["M1", "完成", "拆成多个文件"], ["CI", "排队", "等 runner"]], 1.0)
    assert len(three["widths"]) == 3 and three["table_width"] == sum(three["widths"]) + 2 * 20.0
    assert_no_overlap(three, "three-col")
    six = layout(["A", "B", "C", "D", "E", "F"], [["编号 1001", "第二列", "第三列", "第四列", "第五列", "第六列内容很长需要换行显示"]], 1.0)
    assert len(six["widths"]) == 6 and six["scrolls"] and six["table_width"] > VIEWPORT
    assert_no_overlap(six, "six-col")
    uneven = layout(["A", "B", "C"], [["只有一格", "两格"]], 1.0)
    assert len(uneven["widths"]) == 3 and uneven["rows"][1]["lines"][2] == 0
    assert_no_overlap(uneven, "uneven-row")
    print("PASS 1/3/6-column tables, uneven rows padded with empty cells, wide tables scroll horizontally")

    # 4) 长 URL / 长英文无空格：在 220 内断词换行，不溢出到邻列
    url = "https://github.com/example/harness-mobile/actions/runs/1234567890/attempts/1?check_suite_focus=true"
    url_lay = layout(["链接", "说明"], [[url, "长 URL 不应溢出到邻列"]], 1.0)
    assert url_lay["widths"][0] == 220.0 and url_lay["rows"][1]["lines"][0] >= 2
    word = "Supercalifragilisticexpialidocious" * 3
    word_lay = layout(["token"], [[word]], 1.0)
    assert word_lay["widths"][0] == 220.0 and word_lay["rows"][1]["lines"][0] >= 2
    assert_no_overlap(url_lay, "long-url")
    assert_no_overlap(word_lay, "long-word")
    print(f"PASS long URL wraps into {url_lay['rows'][1]['lines'][0]} lines, long word into {word_lay['rows'][1]['lines'][0]} lines within 220pt")

    # 5) 空单元格 / 全空列：列宽不塌缩（≥40），空文本 0 行，行高由同行其它单元格撑开
    empty_lay = layout(["A", "", "C"], [["", "", ""], ["有内容", "", "右侧内容"]], 1.0)
    assert all(w >= CELL_MIN_WIDTH for w in empty_lay["widths"])
    assert empty_lay["rows"][1]["lines"] == [0, 0, 0] and empty_lay["rows"][1]["height"] == 0.0
    assert empty_lay["rows"][2]["height"] > 0
    assert_no_overlap(empty_lay, "empty-cells")
    print("PASS empty cells keep min column width 40pt, empty row height 0, neighbour row unaffected")

    # 6) 行内代码 / 粗体：测量按等宽代码与实际字重，列宽不被标记符号（反引号/星号）虚增
    plain_w = measure("读取配置", 15.0)
    bold_w = measure("**读取配置**", 15.0)
    code_w = measure("`HMMarkdownTableLayout`", 15.0)
    assert bold_w > plain_w, "粗体单行宽应大于常规"
    assert abs(measure("读取配置", 15.0, header=True) - 15.0 * 1.05 * 4) < 1e-6
    code_expected = sum(char_width(c, max(11.0, 15.0 * 0.92), code=True) for c in "HMMarkdownTableLayout")
    assert abs(code_w - code_expected) < 1e-6, "行内代码应按 0.92× 等宽测量且不计反引号"
    mixed = layout(["项", "值"], [["**粗体**与 `InlineCode` 混排", "`aa` `bb` 多段行内代码加普通文字" * 3]], 1.0)
    assert mixed["widths"][1] == 220.0
    assert_no_overlap(mixed, "inline-code-bold")
    print("PASS inline code/bold measurements: code uses 0.92x monospaced advance, markup delimiters excluded")

    # 7) 大字号 scale=1.6：列宽仍封顶 220、行数增多、行高增大且无重叠
    big = layout(header, rows, 1.6)
    assert abs(big["font_size"] - 24.0) < 1e-9
    assert all(w <= 220.0 and w >= 40.0 for w in big["widths"])
    assert big["rows"][1]["lines"][1] >= lay["rows"][1]["lines"][1]
    assert big["rows"][1]["height"] > lay["rows"][1]["height"]
    assert_no_overlap(big, "scale-1.6")
    print(f"PASS scale 1.6 (24pt): lines {lay['rows'][1]['lines'][1]}->{big['rows'][1]['lines'][1]}, "
          f"row height {lay['rows'][1]['height']:.1f}->{big['rows'][1]['height']:.1f}, no overlap")

    # 8) 缓存键：内容相同键稳定；字号/内容/行数变化键不同（避免错用缓存）
    k1 = cache_key(header, rows, 15.0)
    assert k1 == cache_key(list(header), [list(r) for r in rows], 15.0)
    assert k1 != cache_key(header, rows, 24.0)
    assert k1 != cache_key(header, rows[:-1], 15.0)
    assert k1 != cache_key(header, [rows[0][:1] + ["changed"]] + rows[1:], 15.0)
    print("PASS width cache key stable per content/fontSize and distinct across changes")

    # 9) 分隔线：表头有、正文除最后一行外有、最后一行无；行与行之间恒为 10pt
    flags = [r["rule"] for r in lay["rows"]]
    assert flags[0] is True and all(flags[1:-1]) and flags[-1] is False
    gaps = [b["y"] - (a["y"] + a["height"] + (RULE_INSET if a["rule"] else 0.0)) for a, b in zip(lay["rows"], lay["rows"][1:])]
    assert all(abs(g - 10.0) < 1e-9 for g in gaps)
    print("PASS header/body rule flags and 10pt row gap (last body row has no rule)")

    # 10) 源码不变量：确定性布局、无 Grid、显式列宽、样式令牌、行数上限
    #     （build 125 起表格实现拆到 MarkdownTable.swift；视图接入仍在 MarkdownView.swift）
    here = os.path.dirname(os.path.abspath(__file__))
    root = os.path.abspath(os.path.join(here, "..", ".."))
    src_path = os.path.join(root, "HarnessMobile", "MarkdownView.swift")
    table_path = os.path.join(root, "HarnessMobile", "MarkdownTable.swift")
    src = open(src_path, encoding="utf-8").read()
    table_src = open(table_path, encoding="utf-8").read()
    lines = src.count("\n")
    assert lines <= MAX_FILE_LINES, f"MarkdownView.swift {lines} 行超过 {MAX_FILE_LINES} 上限"
    table_lines = table_src.count("\n")
    assert table_lines <= MAX_FILE_LINES, f"MarkdownTable.swift {table_lines} 行超过 {MAX_FILE_LINES} 上限"
    start = table_src.index("struct HMMarkdownTableBlockView")
    block = table_src[start:]
    assert "Grid(" not in block and "GridRow" not in block, "表格视图不应再使用 Grid"
    assert ".frame(width: columnWidths[column], alignment: .leading)" in block, "单元格必须有确定宽度"
    assert ".fixedSize(horizontal: false, vertical: true)" in block
    assert "HStack(alignment: .top, spacing: HMMarkdownStyle.tableColumnSpacing)" in block
    assert "VStack(alignment: .leading, spacing: HMMarkdownStyle.tableRowSpacing)" in block
    assert "ScrollView(.horizontal, showsIndicators: false)" in block
    assert ".frame(maxWidth: HMMarkdownStyle.tableCellMaxWidth" not in block, "旧的无界 maxWidth 约束应已移除"
    assert "lineSpacing(HMChatMetrics.codeLineSpacing(scale: scale))" in block
    assert ".textSelection" not in block and "lineLimit(" not in block, "单元格不得截断，选区沿用外层 textSelection"
    token_src = src + "\n" + table_src
    for token in ["tableFontSize: CGFloat = 15", "tableColumnSpacing: CGFloat = 20", "tableRowSpacing: CGFloat = 10",
                  "tableCellMaxWidth: CGFloat = 220", "tableMinColumnWidth: CGFloat = 40", "tableRuleInset: CGFloat = 6"]:
        assert token in token_src, f"缺少样式令牌 {token}"
    layout_start = table_src.index("enum HMMarkdownTableLayout")
    layout_end = table_src.index("final class HMMarkdownTableWidthBox")
    layout_block = table_src[layout_start:layout_end]
    assert "min(maxWidth, max(minWidth, widest.rounded(.up)))" in layout_block
    assert "rows.map { $0.count }.max() ?? 0" in layout_block
    assert "measure: (String, HMMarkdownInlineStyle, CGFloat) -> CGFloat" in layout_block
    metrics = open(os.path.join(root, "HarnessMobile", "ChatMetrics.swift"), encoding="utf-8").read()
    assert "static let codeLeading: CGFloat = 3" in metrics, "行距令牌应为正值 3"
    assert "scaled(codeLeading, by: scale)" in metrics
    print(f"PASS source invariants: deterministic table layout, no Grid, explicit width, tokens, "
          f"MarkdownView={lines}/1200 MarkdownTable={table_lines}/1200 lines")

    # 11) 首屏第一条消息 / 历史消息 / 流式完成态共用同一路径（源码核对：itemView 对 .table 直接渲染块视图）
    assert re.search(r"case \.table\(let header, let rows\):\s*\n\s*HMMarkdownTableBlockView\(header: header, rows: rows, scale: settings\.chatFontScale\)", src)
    assert "case .prose, .list, .quote: return true" in src and "case .table, .code, .rule: return false" in src
    print("PASS table path shared by first-screen/history/completed messages; tables stay non-revealable blocks")

    print("ALL MARKDOWN TABLE REPLAY CHECKS PASSED")


if __name__ == "__main__":
    main()
