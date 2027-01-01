#!/usr/bin/env python3
"""纯移动拆分等价校验 v2（Harness Mobile 开发工具）。

用途：把一个 Swift 文件拆成多个文件（同类型 extension / 移出视图 / 移出顶层模型）后，
机械证明「只移动、没有改内容」，替代每批临时写的比对脚本。

用法示例（在仓库根目录）：
  python tools/dev_checks/verify_pure_move.py \
      --base 9b17803 \
      --original HarnessMobile/ChatStore.swift \
      --result HarnessMobile/ChatStore.swift HarnessMobile/ChatModels.swift ...

规则：
  - 基线内容取 `git show <base>:<original>`；结果文件读工作树。
  - 保留缩进，两侧逐行做同样的规范化后比较：
      * 多重集（Counter）必须一一对应（0 丢失 / 0 多余）；
      * 每个结果文件的规范化行序列必须是基线序列的子序列（文件内语句/成员顺序不可变）。
  - 允许的差异（自动规范化，不视为改动）：
      * 行尾空白、空行；
      * **严格合法**的 import 行（`import Module` / `@testable import Module` / `import struct Module.Type`）；
        非法 import 行（如 `import import Foundation`）直接判错；结果文件 import 模块并集必须覆盖基线；
      * 无缩进的独立 `@MainActor` 行、extension 头行（其被扩展类型必须是基线主类型）、无缩进纯 `}` 行；
      * 声明修饰符区的可见性放宽：private/fileprivate → internal，private(set)/fileprivate(set) → internal(set)；
      * 声明修饰符区里显式补写的 internal 前缀（与隐式 internal 等价）。
  - 不允许：任何其它 token 变化（含字符串/注释里的词）、非法 import、缩进/顺序变化、丢行、重复行。

局限：仅做纯文本/结构级校验，不替代 Swift 编译；`check.py` 的括号平衡等检查另行执行。

退出码：0 等价；1 不等价（打印原因/样例）；2 参数/IO/git 错误。仅用 Python 标准库。
"""
from __future__ import annotations

import argparse
import os
import re
import shutil
import subprocess
import sys
from collections import Counter
from pathlib import Path

GIT_FALLBACK = r"C:\Users\Administrator\AppData\Local\GitHubDesktop\app-4.0.0\resources\app\git\cmd\git.exe"

_IMPORT_LOOKS = re.compile(r"^(?:@testable\s+)?import\b")
_IMPORT_VALID = re.compile(
    r"^(?:@testable\s+)?import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?"
    r"([A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*)\s*$"
)
_ATTRIBUTES = r"(?:@[A-Za-z_]\w*(?:\([^)]*\))?\s+)*"
_EXT_HEADER = re.compile(
    r"^(?:" + _ATTRIBUTES + r")extension\s+(?P<owner>[A-Za-z_][\w.]*)(?:\s*:\s*[^{]+)?\s*\{\s*$"
)
_TOP_TYPE = re.compile(
    r"^(?:" + _ATTRIBUTES + r")(?:(?:public|private|fileprivate|internal|open)\s+)?(?:final\s+)?"
    r"(?:class|struct|enum|actor)\s+([A-Za-z_]\w*)"
)
_DECL_KIND = re.compile(r"\b(func|var|let|struct|enum|class|actor|typealias|protocol|init|subscript)\b")
_MOD_BEFORE_INTERNAL = re.compile(
    r"\b(?:static|final|class|override|mutating|nonisolated|isolated|lazy|weak|unowned|dynamic|"
    r"required|convenience|optional|borrowing|consuming)\s+internal\s+"
)
_LEADING_INTERNAL = re.compile(
    r"^((?:" + _ATTRIBUTES + r"))internal\s+"
    r"(?=(?:[A-Za-z_]\w*\s+)*(?:func|var|let|struct|enum|class|actor|typealias|protocol|init|subscript)\b)"
)


def normalize_content(raw: str) -> str | None:
    """规范化一条内容行（保留缩进）；返回 None 表示空行。只改声明修饰符区。"""
    s = raw.rstrip()
    if not s.strip():
        return None
    stripped = s.lstrip()
    indent = s[: len(s) - len(stripped)]
    if stripped.startswith(("//", "///", "/*", "*")):
        return s
    m = _DECL_KIND.search(stripped)
    if not m:
        return s
    head, tail = stripped[: m.start()], stripped[m.start():]
    # 允许的可见性放宽（只作用于声明关键字之前的修饰符区）
    head = re.sub(r"\b(?:private|fileprivate)\(set\)", "internal(set)", head)
    head = re.sub(r"\b(?:private|fileprivate)\b(?!\s*\()", "internal", head)
    # 显式 internal 与隐式 internal 等价（必须在 head+tail 合并后的声明上做，lookahead 才能看到关键字）
    decl = head + tail
    decl = _MOD_BEFORE_INTERNAL.sub(lambda mm: mm.group(0).replace("internal ", ""), decl)
    decl = _LEADING_INTERNAL.sub(r"\1", decl)
    return indent + decl


def analyze(rel: str, text: str, expected_owners: set[str], errors: list[str]):
    """返回 ([(lineno, normalized_line)], [import 顶层模块名])；结构性问题记入 errors。"""
    seq: list[tuple[int, str]] = []
    modules: list[str] = []
    for lineno, raw in enumerate(text.splitlines(), 1):
        stripped = raw.strip()
        if not stripped:
            continue
        if _IMPORT_LOOKS.match(stripped):
            m = _IMPORT_VALID.match(stripped)
            if not m:
                errors.append(f"{rel}:{lineno}: 非法 import 行：'{stripped[:80]}'")
                continue
            modules.append(m.group(1).split(".")[0])
            continue
        if stripped == "@MainActor" and raw == stripped:
            continue
        hm = _EXT_HEADER.match(stripped)
        if hm:
            owner = hm.group("owner")
            if not expected_owners or owner not in expected_owners:
                errors.append(
                    f"{rel}:{lineno}: extension 头扩展的是 {owner}，但基线文件里没有声明这个顶层类型"
                    f"（基线顶层类型：{sorted(expected_owners)}）：'{stripped[:80]}'"
                )
            continue
        if stripped == "}" and raw == "}":
            continue  # 顶层类型/extension 的收尾花括号；带缩进的括号仍参与比较
        norm = normalize_content(raw)
        if norm is not None:
            seq.append((lineno, norm))
    return seq, modules


def first_out_of_order(base_norms: list[str], seq: list[tuple[int, str]]):
    """seq 必须是 base_norms 的子序列；返回第一处不满足的 (下标, 行号, 内容)，否则 None。"""
    i = 0
    for idx, (lineno, norm) in enumerate(seq):
        while i < len(base_norms) and base_norms[i] != norm:
            i += 1
        if i >= len(base_norms):
            return idx, lineno, norm
        i += 1
    return None


def find_git(explicit: str | None) -> str | None:
    if explicit and Path(explicit).exists():
        return explicit
    env = os.environ.get("GIT")
    if env and Path(env).exists():
        return env
    found = shutil.which("git")
    if found:
        return found
    if Path(GIT_FALLBACK).exists():
        return GIT_FALLBACK
    return None


def main() -> int:
    try:
        sys.stdout.reconfigure(encoding="utf-8")
        sys.stderr.reconfigure(encoding="utf-8")
    except Exception:  # noqa: BLE001
        pass

    parser = argparse.ArgumentParser(description="Verify a Swift split is a pure move (no behaviour change)")
    parser.add_argument("--repo", default=None, help="仓库根目录（默认脚本上两级）")
    parser.add_argument("--base", required=True, help="基线 git ref（如 cbdd014 / HEAD）")
    parser.add_argument("--original", required=True, help="基线里的原文件（仓库相对路径）")
    parser.add_argument("--result", nargs="+", default=None, help="结果文件（仓库相对路径，可有多个；默认同 original）")
    parser.add_argument("--git", default=None, help="git 可执行文件路径")
    parser.add_argument("--max-sample", type=int, default=12, help="失败时最多打印多少条样例")
    args = parser.parse_args()

    repo = Path(args.repo).resolve() if args.repo else Path(__file__).resolve().parents[2]
    original = args.original.replace("\\", "/").lstrip("/")
    results = [r.replace("\\", "/").lstrip("/") for r in (args.result or [original])]

    git = find_git(args.git)
    if not git:
        print("[FAIL] 找不到 git（可用 --git 指定）")
        return 2
    proc = subprocess.run(
        [git, "-C", str(repo), "show", f"{args.base}:{original}"],
        capture_output=True,
    )
    if proc.returncode != 0:
        detail = proc.stderr.decode("utf-8", "replace").strip()
        print(f"[FAIL] git show {args.base}:{original} 失败：{detail[:300]}")
        return 2
    base_text = proc.stdout.decode("utf-8-sig", "replace")
    base_lines = base_text.splitlines()

    expected_owners: set[str] = set()
    for line in base_lines:
        m = _TOP_TYPE.match(line)
        if m:
            expected_owners.add(m.group(1))
    # 纯 extension 文件（如 ChatView+Composer.swift）的拆分：结果文件仍扩展基线里已有的同类型。
    # 把基线中的 extension 头所有者一并视为合法 owner；多重集/顺序/import 校验不变。
    for line in base_lines:
        hm = _EXT_HEADER.match(line.strip())
        if hm:
            expected_owners.add(hm.group("owner"))

    errors: list[str] = []
    base_seq, base_modules = analyze(original, base_text, expected_owners, errors)
    base_norms = [x for _, x in base_seq]
    base_count = Counter(base_norms)

    result_count: Counter = Counter()
    result_seqs: dict[str, list[tuple[int, str]]] = {}
    raw_total = 0
    all_modules: set[str] = set()
    missing_files = []
    for rel in results:
        path = repo / rel
        if not path.is_file():
            missing_files.append(rel)
            continue
        lines = path.read_text(encoding="utf-8").splitlines()
        raw_total += len(lines)
        seq, mods = analyze(rel, "\n".join(lines), expected_owners, errors)
        result_seqs[rel] = seq
        result_count.update(x for _, x in seq)
        all_modules.update(mods)
    if missing_files:
        print("[FAIL] 结果文件不存在：" + ", ".join(missing_files))
        return 2

    if base_modules and not all_modules:
        errors.append("结果文件里没有任何合法 import；基线需要的模块都没带过来")
    missing_modules = sorted(set(base_modules) - all_modules)
    if missing_modules:
        errors.append(f"结果文件缺少基线 import 的模块：{', '.join(missing_modules)}")

    print(f"基线 {original} @ {args.base}：{len(base_lines)} 行（顶层类型 {sorted(expected_owners)}；参与比较 {len(base_norms)} 条规范化行）")
    for rel in results:
        lines = (repo / rel).read_text(encoding="utf-8").splitlines()
        print(f"  {len(lines):5} 行  {rel}")

    missing = base_count - result_count
    extra = result_count - base_count
    if missing or extra:
        errors.append(f"多重集不等价：丢失 {sum(missing.values())} 条规范化行，多出 {sum(extra.values())} 条")

    order_failures = []
    for rel, seq in result_seqs.items():
        bad = first_out_of_order(base_norms, seq)
        if bad is not None:
            idx, lineno, norm = bad
            order_failures.append((rel, lineno, norm))
            errors.append(f"{rel}:{lineno}: 在基线序列中按顺序找不到该行（文件内顺序可能被改动）：'{norm[:110]}'")

    if not errors:
        print(
            f"[PASS] 纯移动等价：结果 {len(results)} 个文件共 {raw_total} 行；规范化后与基线多重集完全一致、"
            f"每个文件均为基线顺序的子序列（0 丢失 / 0 多余）；import 合法且覆盖基线模块（{', '.join(sorted(set(base_modules)))}）；"
            f"extension 均扩展基线顶层类型。允许差异仅：声明修饰符区可见性放宽/显式 internal 前缀、合法 import、"
            f"顶层 @MainActor/extension 头/顶层收尾花括号、空行。"
        )
        return 0

    print(f"[FAIL] 纯移动等价校验未通过：{len(errors)} 个问题")
    for e in errors[: args.max_sample]:
        print("  - " + e)
    if len(errors) > args.max_sample:
        print(f"  … 还有 {len(errors) - args.max_sample} 个问题")
    if missing or extra:
        for label, diff in (("缺失（基线有、结果没有）", missing), ("多余（结果有、基线没有）", extra)):
            if not diff:
                continue
            print(f"--- {label} ---")
            for text, count in list(diff.items())[: args.max_sample]:
                print(f"  x{count}  {text[:160]}")
            if len(diff) > args.max_sample:
                print(f"  … 还有 {len(diff) - args.max_sample} 种")
    return 1


if __name__ == "__main__":
    sys.exit(main())
