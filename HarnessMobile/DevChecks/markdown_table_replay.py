#!/usr/bin/env python3
"""Markdown 管道表格列宽 / 行高 + 块解析/增量续解析纯逻辑回放（无 Xcode 环境验证）。

镜像 HarnessMobile/MarkdownView.swift 的 HMMarkdownTableLayout.columnWidths + HMMarkdownTableBlockView
的确定性布局：先按全表单行固有宽定列宽（40..220pt），Text 在确定列宽内换行，行高 = 行内最高单元格
的自然高度，行距 10pt、列距 20pt；同时对照旧 Grid 行为（行高按单行计 → 折行文字与下一行叠印）。
build 130 起另镜像 HMMarkdownParser（块解析纯函数 + 检查点/增量续解析 + 首帧解析策略）：
检查点边界（末行可变不记录、空行保留列表层级、未闭合围栏/表格/引用回退）、语料 × 每个前缀切分
与逐字符追加链的「增量 == 整段」等价性、解析时机决策；并静态核对
HMMarkdownParser/HMMarkdownBlockCache/MarkdownView 的 build 130 源码不变量与行数硬上限。
"""
from __future__ import annotations

import math
import os
import re
import unicodedata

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

SYNC_COLD_PARSE_LIMIT = 3000


# ---------- build 130：HMMarkdownParser 镜像（块解析 + 检查点 + 增量续解析） ----------

def md_normalize(source: str) -> str:
    return source.replace("\r\n", "\n").replace("\r", "\n")


def _trim_ws(text: str) -> str:
    """Swift trimmingCharacters(in: .whitespaces) 的 ASCII 子集（空格 / 制表符）。"""
    return text.strip(" \t")


def _leading_indent(line: str) -> int:
    indent = 0
    for ch in line:
        if ch == " ":
            indent += 1
        elif ch == "\t":
            indent += 4
        else:
            break
    return indent


def _task_marker(text: str):
    lower = text.lower()
    if lower.startswith("[ ] "):
        return ("[ ]", "open")
    if lower.startswith("[~] "):
        return ("[~]", "active")
    if lower.startswith("[x] "):
        return ("[x]", "done")
    return None


def _heading_block(line: str):
    level = 0
    cur = 0
    while cur < len(line) and line[cur] == "#" and level < 6:
        level += 1
        cur += 1
    if level == 0 or cur >= len(line) or line[cur] not in " \t":
        return None
    text = _trim_ws(line[cur:])
    if not text:
        return None
    return ("heading", level, text)


def _is_rule(line: str) -> bool:
    compact = "".join(ch for ch in line if ch not in " \t")
    if len(compact) < 3:
        return False
    first = compact[0]
    if first not in "-*_":
        return False
    return all(ch == first for ch in compact)


def _ordered_text(line: str):
    digits = ""
    cur = 0
    while cur < len(line) and line[cur].isdigit() and len(digits) < 3:
        digits += line[cur]
        cur += 1
    if not digits or cur >= len(line) or line[cur] not in ".)":
        return None
    punct = line[cur]
    after = cur + 1
    if after >= len(line) or line[after] != " ":
        return None
    text = _trim_ws(line[after:])
    if not text:
        return None
    return (digits + punct, text)


def _list_item(line: str):
    for prefix in ("- ", "* ", "• ", "+ "):
        if line.startswith(prefix):
            text = _trim_ws(line[len(prefix):])
            if text:
                return ("•", text)
    ordered = _ordered_text(line)
    if ordered is not None:
        return ordered
    return None


def _is_table_separator(line: str) -> bool:
    if not line.startswith("|") or "-" not in line:
        return False
    return all(ch in "|-: " for ch in line)


def _next_backtick_run(run: int, start: int, chars: list[str]):
    index = start
    while index < len(chars):
        if chars[index] != "`":
            index += 1
            continue
        end = index + 1
        while end < len(chars) and chars[end] == "`":
            end += 1
        if end - index == run:
            return index
        index = end
    return None


def _split_table_cells(line: str) -> list[str]:
    trimmed = _trim_ws(line)
    if "|" not in trimmed:
        return [trimmed]
    chars = list(trimmed)
    count = len(chars)
    index = 1 if chars[0] == "|" else 0
    cells: list[str] = []
    current = ""
    while index < count:
        ch = chars[index]
        if ch == "`":
            end = index + 1
            while end < count and chars[end] == "`":
                end += 1
            run = end - index
            close = _next_backtick_run(run, end, chars)
            if close is not None:
                current += "".join(chars[index:end])
                inner = end
                while inner < close:
                    if chars[inner] == "\\" and inner + 1 < close and chars[inner + 1] == "|":
                        current += "|"
                        inner += 2
                    else:
                        current += chars[inner]
                        inner += 1
                current += "".join(chars[close:close + run])
                index = close + run
            else:
                current += "".join(chars[index:end])
                index = end
            continue
        if ch == "\\":
            end = index
            while end < count and chars[end] == "\\":
                end += 1
            run = end - index
            if end < count and chars[end] == "|":
                if run % 2 == 0:
                    current += "".join(chars[index:end])
                    index = end
                else:
                    current += "".join(chars[index:end - 1])
                    current += "|"
                    index = end + 1
                continue
            current += "".join(chars[index:end])
            index = end
            continue
        if ch == "|":
            if index == count - 1:
                break
            cells.append(_trim_ws(current))
            current = ""
            index += 1
            continue
        current += ch
        index += 1
    cells.append(_trim_ws(current))
    return cells


def _md_parse_core(lines, start_blocks, start_indents, start_level, base_line, base_off, initial_cp):
    """与 HMMarkdownParser.parseResult(normalized:resuming:) 一一对应的状态机。
    checkpoint = (lineIndex, utf8Offset, blocks, listIndents, listLevel)；blocks 元素为不可变 tuple。"""
    blocks = list(start_blocks)
    para: list[str] = []
    list_marker = [None]
    list_indents = list(start_indents)
    list_level = [start_level]
    n = len(lines)
    offsets = []
    acc = 0
    for ln in lines:
        offsets.append(acc)
        acc += len(ln.encode("utf-8")) + 1
    best = [initial_cp]

    def flush_paragraph():
        if not para:
            return
        text = "\n".join(para).strip()
        para.clear()
        if not text:
            list_marker[0] = None
            return
        marker = list_marker[0]
        if marker is None:
            blocks.append(("paragraph", text))
            list_marker[0] = None
            return
        if marker == "•":
            tm = _task_marker(text)
            if tm is not None:
                rest = _trim_ws(text[len(tm[0]):])
                if rest:
                    blocks.append(("task", list_level[0], tm[1], rest))
                list_marker[0] = None
                return
        if marker == "•":
            blocks.append(("bullet", list_level[0], text))
        else:
            blocks.append(("ordered", list_level[0], marker, text))
        list_marker[0] = None

    def end_list(raw):
        if not raw or raw[0] not in " \t":
            list_indents.clear()

    index = 0
    while index < n:
        # 检查点：顶层循环起点 + 段落已 flush + 本行内容在追加中不可变（index 0 或后面还有一行）。
        if (not para and list_marker[0] is None) and (index == 0 or index < n - 1):
            best[0] = (base_line + index, base_off + offsets[index], list(blocks),
                       list(list_indents), list_level[0])
        raw = lines[index]
        trimmed = _trim_ws(raw)
        if trimmed.startswith("```") or trimmed.startswith("~~~"):
            flush_paragraph()
            end_list(raw)
            fence = trimmed[:3]
            language = _trim_ws(trimmed[3:])
            code_lines = []
            index += 1
            while index < n:
                candidate = _trim_ws(lines[index])
                if candidate.startswith(fence):
                    index += 1
                    break
                code_lines.append(lines[index])
                index += 1
            blocks.append(("code", language, "\n".join(code_lines)))
            continue
        if trimmed == "":
            flush_paragraph()
            index += 1
            continue
        heading = _heading_block(trimmed)
        if heading is not None:
            flush_paragraph()
            end_list(raw)
            blocks.append(heading)
            index += 1
            continue
        if _is_rule(trimmed):
            flush_paragraph()
            end_list(raw)
            blocks.append(("rule",))
            index += 1
            continue
        if trimmed.startswith(">"):
            flush_paragraph()
            end_list(raw)
            quote_lines = []
            while index < n:
                line = _trim_ws(lines[index])
                if not line.startswith(">"):
                    break
                content = line[1:]
                if content.startswith(" "):
                    content = content[1:]
                quote_lines.append(content)
                index += 1
            quote = "\n".join(quote_lines).strip()
            if quote:
                blocks.append(("quote", quote))
            continue
        if (trimmed.startswith("|") and index + 1 < n
                and _is_table_separator(_trim_ws(lines[index + 1]))):
            flush_paragraph()
            end_list(raw)
            header = _split_table_cells(trimmed)
            column_count = len(header)
            rows = []
            index += 2
            while index < n:
                row_line = _trim_ws(lines[index])
                if not row_line.startswith("|"):
                    break
                cells = _split_table_cells(row_line)
                if len(cells) < column_count:
                    cells = cells + [""] * (column_count - len(cells))
                elif len(cells) > column_count:
                    cells = cells[:column_count]
                rows.append(tuple(cells))
                index += 1
            if column_count > 0 and not all(c == "" for c in header):
                blocks.append(("table", tuple(header), tuple(rows)))
            continue
        item = _list_item(trimmed)
        if item is not None:
            flush_paragraph()
            indent = _leading_indent(raw)
            while list_indents and list_indents[-1] > indent:
                list_indents.pop()
            if not list_indents or list_indents[-1] != indent:
                list_indents.append(indent)
            list_level[0] = min(len(list_indents) - 1, 3)
            list_marker[0] = item[0]
            para.append(item[1])
            index += 1
            continue
        end_list(raw)
        para.append(raw)
        index += 1
    flush_paragraph()
    return blocks, best[0]


MD_INITIAL_CHECKPOINT = (0, 0, [], [], 0)


def md_parse(source: str, checkpoint=None):
    """整段（checkpoint=None）或从检查点续解析（source 为归一化文本，以旧文本为前缀）。"""
    text = md_normalize(source)
    lines = text.split("\n")
    if checkpoint is None:
        return _md_parse_core(lines, [], [], 0, 0, 0, MD_INITIAL_CHECKPOINT)
    tail = text.encode("utf-8")[checkpoint[1]:].decode("utf-8")
    return _md_parse_core(tail.split("\n"), checkpoint[2], checkpoint[3], checkpoint[4],
                          checkpoint[0], checkpoint[1], checkpoint)


def md_parse_mode(is_cached: bool, incremental_match: str, utf8_count: int, is_streaming: bool) -> str:
    """镜像 HMMarkdownTextPolicy.parseMode（P0-C 首帧解析时机；P2-B 修订）：
    incremental_match ∈ {"none", "initial", "resumable"}（由缓存按非空 source + 精确 UTF-8 字节前缀 +
    检查点 lineIndex > 0 判定）。resumable → 同步增量；initial 仅流式同步整段（非流式按冷文本上限）；
    none → 短文本同步整段、冷长文本后台（流式冷长文本也后台）。"""
    if is_cached:
        return "cached"
    if incremental_match == "resumable":
        return "incremental"
    if incremental_match == "initial" and is_streaming:
        return "synchronousFull"
    return "synchronousFull" if utf8_count <= SYNC_COLD_PARSE_LIMIT else "background"


MD_CORPUS = [
    "",
    "hello",
    "你好，世界！",
    "第一段。\n\n第二段。",
    "第一段。\n第二段续行",
    "# 标题\n\n正文 **粗体** 和 `code`。",
    "## H2\n段落\n### H3\n\n- a\n- b\n  - c\n1. one\n2. two\n",
    "- [ ] todo\n- [x] done\n- [~] doing\n",
    "> 引用一\n> 引用二\n\n> 第二段引用",
    "```swift\nlet x = 1\nprint(x)\n```\n\n结束。",
    "前言\n\n```python\nunclosed fence\nline2",
    "~~~js\nconst a = 1;\n~~~",
    "| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |\n\n尾巴",
    "intro\n\n| a | b |\n|:-|-:|\n| `x|y` | **b** |",
    "| a | b |\n|---|---|\n| only |",
    "---\n\n***\n\n___",
    "段落一\n\n---\n\n段落二\n\n1. first\n   续行\n2. second\n\n结尾",
    "1) paren\n2) paren2",
    "混合\n\n- 列表\n  续行 **粗体**\n\n  松散段\n\n> 引用\n\n# 标题\n\n`inline` [link](https://x.y)\n",
    "tab\t缩进\n\n\t- tab item\n\t- b",
    "  - nested\n    - deeper\n- top\n",
    "**bold**\n\n*em*\n\n~~del~~\n",
    "| h |\n|---|\n| `a\\|b` |\n| c\\\\|d |",
    "line with trailing spaces   \n\nnext\n",
    "a\n\n\n\nb\n\n\n",
    "no newline at end",
    "```\ncode\n~~~\nstill code\n```",
    "|a|\n|-|\n|x|\ny",
    "- item\ncontinuation line\n- item2",
    "# h1\n## h2\n#### h4\n#nospace\n####### seven",
    "> q1\n> - not a list\n>> nested",
    "a\r\nb\r\n\r\nc\r\n",
    "混合 CRLF\r\n\r\n> q\r\n\r\n```\r\ncode\r\n```\r\n\r\ntail",
]

MD_STREAM_SAMPLES = [
    "第一段。\n\n第二段 **粗体**。\n\n- 项一\n- 项二\n  续行\n\n> 引用\n\n```swift\nlet a = 1\n```\n\ntail",
    "> 引用一\n> 引用二\n\n> 第三段\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n结束",
]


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

    # 12) build 130 B3：增量续解析检查点边界（纯逻辑镜像）
    #     - 末行（会被追加改写）不记录检查点：仅由 EOF 截断的引用 / 表格 / 段落必须回退重解析；
    #     - 空行不清列表层级：检查点带 listIndents / listLevel；
    #     - 未闭合围栏 / 表格回退到构造起点（已确定的前缀块复用）；已闭合围栏后的空行是稳定边界。
    cp = md_parse("p1\n\np2")[1]
    assert (cp[0], cp[1], cp[2]) == (0, 0, []), cp
    cp = md_parse("p1\n\np2\n")[1]
    assert (cp[0], cp[1]) == (2, 4) and cp[2] == [("paragraph", "p1")], cp
    cp = md_parse("第一段。\n\n第二段。\n")[1]
    assert (cp[0], cp[1]) == (2, 14) and cp[2] == [("paragraph", "第一段。")], cp
    cp = md_parse("- a\n- b\n\n- c\n")[1]
    assert (cp[0], cp[1]) == (3, 9) and cp[2] == [("bullet", 0, "a"), ("bullet", 0, "b")], cp
    assert cp[3] == [0] and cp[4] == 0, cp
    assert md_parse("- a\n- b\n\n- c")[1][0] == 0
    cp = md_parse("p1\n\n```swift\ncode")[1]
    assert (cp[0], cp[1]) == (2, 4) and cp[2] == [("paragraph", "p1")], cp
    cp = md_parse("intro\n\n| a | b |\n|---|---|\n| 1 | 2 |")[1]
    assert (cp[0], cp[1]) == (2, 7) and cp[2] == [("paragraph", "intro")], cp
    cp = md_parse("p1\n\n```\ncode\n```\n\np2")[1]
    assert (cp[0], cp[1]) == (5, 17) and len(cp[2]) == 2, cp
    assert md_parse("## Hi\n")[1][0] == 0 and md_parse("## Hi\n\n")[1][0] == 1
    assert md_parse("p1\n\n> quote")[1][0] == 0
    # 仅由 EOF 截断的连续引用：新文本把它续上时必须合并成一个引用块（旧检查点会拆成两块）。
    cp = md_parse("> 引用一\n")[1]
    assert cp[0] == 0 and cp[2] == []
    grown = "> 引用一\n> 引用二\n\n> 第三段"
    resumed = md_parse(grown, cp)[0]
    assert resumed == md_parse(grown)[0]
    assert resumed == [("quote", "引用一\n引用二"), ("quote", "第三段")]
    # 续解析保持列表层级与表格补行。
    cp = md_parse("- a\n- b\n\n- c\n")[1]
    grown_list = "- a\n- b\n\n- c\n  - d\n"
    assert md_parse(grown_list, cp)[0] == md_parse(grown_list)[0]
    assert md_parse(grown_list, cp)[0][-1] == ("bullet", 1, "d")
    cp = md_parse("intro\n\n| a | b |\n|---|---|\n| 1 | 2 |")[1]
    grown_table = "intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |"
    assert md_parse(grown_table, cp)[0] == md_parse(grown_table)[0]
    assert md_parse(grown_table, cp)[0][-1] == ("table", ("a", "b"), (("1", "2"), ("3", "4")))
    print("PASS build 130 incremental checkpoints: mutable trailing line excluded, list state kept, "
          "unclosed fence/table/quote fall back, EOF-truncated quote merges on append")

    # 13) build 130 B3 等价性：语料 × 每个前缀切分 → 续解析 == 整段 parse；再续解析仍等价；
    #     流式逐字符追加链（最近记录是前缀才续解析）每一步 == 整段 parse。
    prefix_cases = 0
    for sample in MD_CORPUS:
        full_blocks, _full_cp = md_parse(sample)
        for k in range(len(sample) + 1):
            prefix = sample[:k]
            cp = md_parse(prefix)[1]
            resumed, cp2 = md_parse(sample, cp)
            assert resumed == full_blocks, (sample, k, resumed, full_blocks)
            again, _ = md_parse(sample, cp2)
            assert again == full_blocks, (sample, k, "chained resume diverged")
            prefix_cases += 1
    chain_cases = 0
    for sample in MD_STREAM_SAMPLES:
        prev_source = ""
        cp = MD_INITIAL_CHECKPOINT
        for k in range(1, len(sample) + 1):
            current = sample[:k]
            current_norm = md_normalize(current)
            if current_norm.startswith(prev_source):
                blocks, cp = md_parse(current, cp)
            else:
                blocks, cp = md_parse(current)
            assert blocks == md_parse(current)[0], (sample, k)
            prev_source = current_norm
            chain_cases += 1
    print(f"PASS build 130 incremental equivalence: {prefix_cases} prefix cuts + {chain_cases} "
          f"char-by-char appends equal full parse")

    # 14) build 130 P0-C 首帧解析时机（纯逻辑镜像，P2-B 修订）：
    #     缓存命中 / resumable 增量 → 同步；initial 仅流式同步整段；冷长文本（含 initial 非流式）→ 后台。
    L = SYNC_COLD_PARSE_LIMIT
    assert md_parse_mode(True, "none", 10 ** 6, False) == "cached"
    assert md_parse_mode(True, "resumable", 10, True) == "cached"
    assert md_parse_mode(False, "resumable", 10 ** 6, False) == "incremental"
    assert md_parse_mode(False, "resumable", 10 ** 6, True) == "incremental"
    assert md_parse_mode(False, "none", 0, False) == "synchronousFull"
    assert md_parse_mode(False, "none", L, False) == "synchronousFull"
    assert md_parse_mode(False, "none", L + 1, False) == "background"
    assert md_parse_mode(False, "none", L + 1, True) == "background"
    # P2-B：上一条短消息是下一条长回复的字节前缀（检查点初始态 = 无前缀收益）→ 不绕过后台冷解析。
    assert md_parse_mode(False, "initial", L + 1, False) == "background"
    assert md_parse_mode(False, "initial", L + 1, True) == "synchronousFull"
    assert md_parse_mode(False, "initial", L, False) == "synchronousFull"
    print("PASS build 130 cold-parse policy: cached/resumable sync; initial checkpoint only syncs while streaming; "
          "cold long text goes background")

    # 15) build 130 源码不变量：纯函数解析 + 检查点规则 + 缓存（NSCache / 增量环 / 后台去重）+ 视图接入。
    parser_path = os.path.join(root, "HarnessMobile", "HMMarkdownParser.swift")
    cache_path = os.path.join(root, "HarnessMobile", "HMMarkdownBlockCache.swift")
    parser_src = open(parser_path, encoding="utf-8").read()
    cache_src = open(cache_path, encoding="utf-8").read()
    for path_name, file_src in (("HMMarkdownParser.swift", parser_src),
                                ("HMMarkdownBlockCache.swift", cache_src)):
        file_lines = len(file_src.splitlines())
        assert file_lines <= MAX_FILE_LINES, f"{path_name} {file_lines} 行超过 {MAX_FILE_LINES} 上限"
    for token in ("enum HMMarkdownTaskState: Equatable, Sendable",
                  "enum HMMarkdownBlock: Equatable, Sendable",
                  "struct HMMarkdownParseCheckpoint: Equatable, Sendable",
                  "struct HMMarkdownParseResult: Equatable, Sendable",
                  "enum HMMarkdownTextPolicy",
                  "static let synchronousColdParseLimit = 3_000",
                  "enum ParseMode: Equatable, Sendable",
                  "enum HMMarkdownIncrementalMatch: Equatable, Sendable",
                  "static func parseMode(isCached: Bool,",
                  "incrementalMatch: HMMarkdownIncrementalMatch,",
                  "utf8Count: Int,",
                  "isStreaming: Bool) -> ParseMode",
                  "if isCached { return .cached }",
                  "if incrementalMatch == .resumable { return .incremental }",
                  "if incrementalMatch == .initial && isStreaming { return .synchronousFull }",
                  "return allowsSynchronousColdParse(utf8Count: utf8Count) ? .synchronousFull : .background",
                  "static func parseResult(normalized source: String,",
                  "resuming checkpoint: HMMarkdownParseCheckpoint?) -> HMMarkdownParseResult",
                  "String(decoding: source.utf8.dropFirst(checkpoint.utf8Offset), as: UTF8.self)",
                  "if paragraphLines.isEmpty, listMarker == nil, index == 0 || index < lines.count - 1 {",
                  "blocks: blocks, listIndents: listIndents, listLevel: listLevel)",
                  "static func normalize(_ source: String) -> String"):
        assert token in parser_src, f"HMMarkdownParser.swift 缺少 {token}"
    assert "parseResult(normalized: normalize(source), resuming: nil)" in parser_src
    for token in ("final class HMMarkdownBlockCache: @unchecked Sendable",
                  "static let maxIncrementalRecords = 6",
                  "private let cache = NSCache<NSString, HMMarkdownBlockCacheBox>()",
                  "cache.countLimit = 2048",
                  "cache.totalCostLimit = 2 * 1024 * 1024",
                  "func cachedBlocks(for text: String) -> [HMMarkdownBlock]?",
                  "func incrementalMatch(for text: String) -> HMMarkdownIncrementalMatch",
                  "func canResumeIncrementally(for text: String) -> Bool",
                  "return record.checkpoint.lineIndex > 0 ? .resumable : .initial",
                  "for record in records.reversed() where !record.source.isEmpty {",
                  "if normalized.utf8.starts(with: record.source.utf8) {",
                  "HMMarkdownParser.parseResult(normalized: normalized, resuming: record.checkpoint)",
                  "Task.detached(priority: .userInitiated)",
                  "inFlight[text] = BackgroundParse(token: token, task: task)",
                  "let result = await task.value",
                  "cache.setObject(HMMarkdownBlockCacheBox(result: result), forKey: text as NSString, cost: text.utf8.count + 64)",
                  "records.removeAll { $0.source.utf8.elementsEqual(normalized.utf8) }",
                  "records.removeFirst(records.count - Self.maxIncrementalRecords)"):
        assert token in cache_src, f"HMMarkdownBlockCache.swift 缺少 {token}"
    assert "normalized.hasPrefix(record.source)" not in cache_src, \
        "前缀判定不得用 String.hasPrefix（规范等价：NFC/NFD 字节不同也 true → 旧字节偏移续解析错位）"
    assert "$0.source == normalized" not in cache_src, "记录同源去重也按字节（String == 是规范等价）"
    # 视图接入：body 不再同步整段 parse；冷长文本先占位、.task(id: text) 后台解析；增量/缓存同步进入揭示计划。
    assert "HMMarkdownBlockCache.shared.blocks(for: text)" not in src, \
        "body 不得直接同步整段解析（必须走 resolveBlocks 的缓存/增量/同步上限分流）"
    for token in ("@State private var asyncBlocks: AsyncBlocks?",
                  "@State private var settleGate = HMMarkdownSettleGate()",
                  "if let ready = asyncBlocks, ready.text == text {",
                  "settleGate.noteBlocksReady()",
                  "settleGate.notePlaceholder()",
                  "let mode = HMMarkdownTextPolicy.parseMode(",
                  "isCached: cached != nil,",
                  "let match = cached == nil ? cache.incrementalMatch(for: text) : HMMarkdownIncrementalMatch.none",
                  "incrementalMatch: match,",
                  "isStreaming: isStreaming)",
                  "blocks = cache.incrementalBlocks(for: text) ?? cache.fullBlocks(for: text)",
                  "case .synchronousFull:",
                  "blocks = cache.fullBlocks(for: text)",
                  "case .background:",
                  "blocks = nil",
                  "if blocks == nil { settleGate.notePlaceholder() } else { settleGate.noteBlocksReady() }",
                  ".task(id: text) {",
                  "let result = await HMMarkdownBlockCache.shared.parseInBackground(for: text)",
                  "if Task.isCancelled { return }",
                  "asyncBlocks = AsyncBlocks(text: text, blocks: result.blocks)",
                  "private func resolveBlocks() -> [HMMarkdownBlock]?",
                  "private var skeletonPlaceholder: some View",
                  "private func renderedBlocks(_ blocks: [HMMarkdownBlock]) -> some View",
                  "let snapshot = revealSnapshot(plan)",
                  "guard let onRevealSettled, settleGate.blocksReady else { return }",
                  "let _ = notifySettledIfNeeded()"):
        assert token in src, f"MarkdownView.swift 缺少 build 130 接入 {token}"
    assert "final class HMMarkdownSettleGate" in src
    assert "guard let onRevealSettled, !isStreaming, !revealBox.isRevealing else { return }" not in src
    placeholder_block = src[src.index("private var skeletonPlaceholder"):
                            src.index("private func skeletonBar")]
    assert "HMStreamReveal" not in placeholder_block and "Text(" not in placeholder_block, \
        "冷解析占位不得解析 / 不得挂揭示视图 / 不得显示旧文本块"
    assert "notifySettledIfNeeded" not in placeholder_block and "revealSnapshot" not in placeholder_block, \
        "占位分支不得派发落定通知 / 不得同步揭示队列（footer 在骨架上不提前显形）"
    assert src.index("private func resolveBlocks") < src.index("private func renderedBlocks")
    render_block = src[src.index("private func renderedBlocks"):src.index("private func notifySettledIfNeeded")]
    assert "let plan = Self.makePlan(from: blocks)" in render_block, "渲染计划必须与当期 blocks 同拍构建"
    assert "let snapshot = revealSnapshot(plan)" in render_block, "揭示队列必须与当期计划同拍 sync"
    print(f"PASS build 130 source invariants: pure parser + checkpoint rule + NSCache/incremental ring/background "
          f"dedupe + placeholder/async wiring; HMMarkdownParser={len(parser_src.splitlines())}/1200 "
          f"HMMarkdownBlockCache={len(cache_src.splitlines())}/1200 MarkdownView={len(src.splitlines())}/1200")

    # 16) build 130 复核 P2（xiaohuanxiong 第二意见）镜像：字节前缀 / 空记录 / 初始检查点 / NFC-NFD。
    def md_byte_prefix(text: str, prefix: str) -> bool:
        return text.encode("utf-8").startswith(prefix.encode("utf-8"))

    def md_incremental_match(records, text: str) -> str:
        """镜像 HMMarkdownBlockCache.incrementalMatch：最近优先、空 source 跳过、精确 UTF-8 字节前缀、
        检查点 lineIndex > 0（有前缀收益）才算 resumable，否则 initial；无匹配 none。"""
        norm = md_normalize(text)
        for source, ckpt in reversed(records):
            if not source:
                continue
            if md_byte_prefix(norm, source):
                return "resumable" if ckpt[0] > 0 else "initial"
        return "none"

    composed = "第一段。\n\n" + "é" * 5 + "\n\n第二段。\n"
    decomposed = "第一段。\n\n" + "e\u0301" * 5 + "\n\n第二段。\n\n追加\n"
    assert unicodedata.normalize("NFC", decomposed).startswith(composed), "NFC 规范等价下旧 hasPrefix 会误判为前缀"
    assert not decomposed.startswith(composed), "Python 码点前缀按精确比较 → false"
    assert not md_byte_prefix(decomposed, composed), "UTF-8 字节前缀不同（NFC é=C3A9 vs NFD e+CC81）"
    composed_ckpt = md_parse(composed)[1]
    assert composed_ckpt[0] > 0, "NFC 文本的检查点应在非首行（旧字节偏移才会错位）"
    records = [(md_normalize(composed), composed_ckpt)]
    assert md_incremental_match(records, decomposed) == "none", "字节前缀不成立 → 不匹配、不续解析"
    assert md_parse(decomposed)[0] == [("paragraph", "第一段。"), ("paragraph", "e\u0301" * 5),
                                        ("paragraph", "第二段。"), ("paragraph", "追加")]
    # 空记录不构成前缀（否则任意长文本都命中为可增量、绕过 P0-C 后台冷解析）。
    assert md_incremental_match([("", MD_INITIAL_CHECKPOINT)], "任意冷文本") == "none"
    # 初始检查点记录（单段短文本 EOF → lineIndex 0）是长文本前缀但无收益：.initial。
    short_ckpt = md_parse("好的")[1]
    assert short_ckpt[0] == 0
    long_text = "好的" + "很长的内容。\n\n" * 400
    assert len(long_text.encode("utf-8")) > SYNC_COLD_PARSE_LIMIT
    assert md_incremental_match([(md_normalize("好的"), short_ckpt)], long_text) == "initial"
    assert md_parse_mode(False, "initial", len(long_text.encode("utf-8")), False) == "background"
    assert md_parse_mode(False, "initial", len(long_text.encode("utf-8")), True) == "synchronousFull"
    print("PASS build 130 P2 review mirror: NFC/NFD byte-prefix rejected; empty record ignored; "
          "initial checkpoint does not bypass background cold parse")

    print("ALL MARKDOWN TABLE REPLAY CHECKS PASSED")


if __name__ == "__main__":
    main()
