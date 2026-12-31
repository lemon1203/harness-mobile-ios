#!/usr/bin/env python3
"""Harness Mobile 静态审查。

在没有 Xcode / Swift 编译器的 Windows 机器和 CI 上先做一轮快速检查，
拦截那些「没有编译器也能确定」的问题，减少把明显错误推到 CI 再返工的次数。

检查项：
  1. Swift：注释/字符串/插值掩码后检查括号配对；禁止把 C 的 `char` 写进 Swift
     （应为 `c c har`）；检查指针泛型参数是否以大写字母开头；import 白名单；
     顶层类型重名；跨文件引用 private/fileprivate 成员（含字符串插值里的裸调用、
     Self./self. 访问、private(set) 跨文件写入）；冲突标记残留。
  2. JavaScript：node --check（main.mjs、shim、patches 等）。
  3. JSON：解析 nodejs-project 下的 package.json。
  4. YAML：project.yml、workflow、patches（可选，需要 PyYAML 或 js-yaml）。

用法：
  python tools/dev_checks/check.py [--root .] [--node PATH] [--js-yaml PATH]

退出码：0 全部通过（或有明确提示的 SKIP）；1 有 FAIL。
仅使用 Python 标准库。
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

SWIFT_IMPORT_ALLOWLIST = {
    "Foundation",
    "SwiftUI",
    "UIKit",
    "Combine",
    "Security",
    "CryptoKit",
    "QuickLook",
    "AVFoundation",
    "PhotosUI",
    "Photos",
    "ImageIO",
    "UniformTypeIdentifiers",
    "NodeMobile",
    "OSLog",
    "UserNotifications",
    "SafariServices",
}

# 常见误写：C 里的 char 在 Swift 里是 c c har（或直接用 Int8/UInt8）；小写 char 不存在。
SWIFT_BAD_TYPE_TOKENS = {"char": "Swift 中没有小写 char；C 的 char 应写 c c har（或 Int8/UInt8）"}


def mask_swift(source: str) -> str:
    """把注释和字符串字面量内容替换成空格，保留换行与 \\(...) 插值里的代码。"""
    out: list[str] = []
    i = 0
    n = len(source)
    mode = "code"
    line_comment = False
    block_depth = 0
    interps: list[list] = []  # [return_mode, paren_depth]

    while i < n:
        c = source[i]
        nxt = source[i + 1] if i + 1 < n else ""

        if mode == "code":
            if c == "/" and nxt == "/":
                mode = "line"
                out.extend("  ")
                i += 2
                continue
            if c == "/" and nxt == "*":
                mode = "block"
                block_depth = 1
                out.extend("  ")
                i += 2
                continue
            if c == '"':
                if source[i : i + 3] == '"""':
                    mode = "mstring"
                    out.extend("   ")
                    i += 3
                    continue
                mode = "string"
                out.append(" ")
                i += 1
                continue
            if c == "(" and interps:
                interps[-1][1] += 1
            elif c == ")" and interps:
                if interps[-1][1] == 0:
                    ret, _ = interps.pop()
                    mode = ret
                    out.append(" ")
                    i += 1
                    continue
                interps[-1][1] -= 1
            out.append(c)
            i += 1
            continue

        if mode == "line":
            if c == "\n":
                mode = "code"
                out.append("\n")
            else:
                out.append(" ")
            i += 1
            continue

        if mode == "block":
            if c == "/" and nxt == "*":
                block_depth += 1
                out.extend("  ")
                i += 2
                continue
            if c == "*" and nxt == "/":
                block_depth -= 1
                out.extend("  ")
                i += 2
                if block_depth == 0:
                    mode = "code"
                continue
            out.append("\n" if c == "\n" else " ")
            i += 1
            continue

        # string / mstring
        if c == "\\":
            if nxt == "(":
                interps.append([mode, 0])
                mode = "code"
                out.extend("  ")
                i += 2
                continue
            out.append(" ")
            if i + 1 < n:
                out.append("\n" if nxt == "\n" else " ")
            i += 2
            continue
        if mode == "string" and c == '"':
            mode = "code"
            out.append(" ")
            i += 1
            continue
        if mode == "mstring" and source[i : i + 3] == '"""':
            mode = "code"
            out.extend("   ")
            i += 3
            continue
        out.append("\n" if c == "\n" else " ")
        i += 1

    return "".join(out)


def line_col(text: str, pos: int) -> tuple[int, int]:
    line = text.count("\n", 0, pos) + 1
    last_nl = text.rfind("\n", 0, pos)
    col = pos - last_nl
    return line, col


def check_balance(masked: str, rel: str, errors: list[str]) -> None:
    pairs = {")": "(", "]": "[", "}": "{"}
    stack: list[tuple[str, int]] = []
    for i, ch in enumerate(masked):
        if ch in "([{":
            stack.append((ch, i))
        elif ch in ")]}":
            if not stack or stack[-1][0] != pairs[ch]:
                line, col = line_col(masked, i)
                errors.append(f"{rel}:{line}:{col}: 多余的 '{ch}' 或括号不匹配")
                return
            stack.pop()
    if stack:
        ch, i = stack[-1]
        line, col = line_col(masked, i)
        errors.append(f"{rel}:{line}:{col}: '{ch}' 未闭合")


_VALID_IMPORT_LINE = re.compile(
    r"^[ \t]*(?:@testable[ \t]+)?import[ \t]+"
    r"(?:(?:typealias|struct|class|enum|protocol|let|var|func)[ \t]+)?"
    r"([A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*)[ \t]*$"
)


def check_swift_file(path: Path, root: Path, errors: list[str]) -> None:
    rel = path.relative_to(root).as_posix()
    text = path.read_text(encoding="utf-8")
    if not text.strip():
        errors.append(f"{rel}: 文件为空")
        return
    for marker in ("<<<<<<<", "=======", ">>>>>>>"):
        if marker in text:
            errors.append(f"{rel}: 有冲突标记残留 {marker}")
    masked = mask_swift(text)
    check_balance(masked, rel, errors)

    if masked.count("/*") != 0 or masked.count("*/") != 0:
        errors.append(f"{rel}: 块注释未闭合")

    for token, hint in SWIFT_BAD_TYPE_TOKENS.items():
        for m in re.finditer(rf"(?<![A-Za-z0-9_]){re.escape(token)}(?![A-Za-z0-9_])", masked):
            line, col = line_col(masked, m.start())
            errors.append(f"{rel}:{line}:{col}: {hint}")

    # 指针泛型参数不应是小写标识符（例如 <char>），合法写法是大写开头或 c c har。
    ptr = re.compile(r"Unsafe(?:Mutable)?(?:Raw)?(?:Buffer)?Pointer\s*<\s*([^<>]+?)\s*>")
    for m in ptr.finditer(masked):
        arg = m.group(1).strip()
        head = arg.split()[0] if arg.split() else arg
        if head and head[0].islower() and head not in {"any", "some"}:
            line, col = line_col(masked, m.start())
            errors.append(f"{rel}:{line}:{col}: 指针泛型参数 '{arg}' 不是有效的 Swift 类型（是否漏写 c c har / Int8？）")

    # import 语法 + 白名单（避免 `import import X` 这类非法写法被静默跳过）
    for m in re.finditer(r"(?m)^[ \t]*(?:@testable[ \t]+)?import\b[^\n]*$", masked):
        raw_line = m.group(0)
        vm = _VALID_IMPORT_LINE.match(raw_line)
        line, col = line_col(masked, m.start())
        if not vm:
            errors.append(f"{rel}:{line}:{col}: import 语法非法：'{raw_line.strip()[:80]}'")
            continue
        module = vm.group(1).split(".")[0]
        if module not in SWIFT_IMPORT_ALLOWLIST:
            errors.append(f"{rel}:{line}:{col}: import {module} 不在白名单内（确认 Xcode/NodeMobile 是否提供）")

    # `some` 返回前缺少 return（简易启发式仅看单行声明后无大括号的）
    for m in re.finditer(r"(?m)^\s*(?:@\w+\s+)*(?:private\s+|fileprivate\s+|internal\s+|public\s+)?func\s+\w+\([^)]*\)\s*->\s*some\s+[\w.<>?]+\s*\{\s*(return\b|[A-Za-z_])", masked):
        if "@ViewBuilder" in m.group(0):
            continue
        if m.group(1) != "return":
            line, col = line_col(masked, m.start())
            errors.append(f"{rel}:{line}:{col}: 返回 some View 的函数体若只有单条表达式需要 return，或使用 @ViewBuilder")


def check_top_level_types(swift_files: list[Path], root: Path, errors: list[str]) -> None:
    seen: dict[str, str] = {}
    decl = re.compile(
        r"(?m)^(?:@[A-Za-z_][A-Za-z0-9_]*(?:\([^)]*\))?\s+)*"
        r"(?:(?:public|private|fileprivate|internal|open)\s+)?(?:final\s+)?"
        r"(?:class|struct|enum|protocol|actor)\s+([A-Za-z_][A-Za-z0-9_]*)"
    )
    for path in swift_files:
        rel = path.relative_to(root).as_posix()
        masked = mask_swift(path.read_text(encoding="utf-8"))
        for m in decl.finditer(masked):
            name = m.group(1)
            line, _ = line_col(masked, m.start())
            if name in seen:
                errors.append(f"{rel}:{line}: 顶层类型 {name} 与 {seen[name]} 重复")
            else:
                seen[name] = f"{rel}:{line}"


# ---------------------------------------------------------------------------
# 跨文件 private/fileprivate 成员引用（拆分大文件后最容易踩的 Swift 访问控制坑）
#
# 纯名字扫描会误报（不同文件里的局部变量/参数经常和 private 属性同名），所以这里只在
# 「另一个文件声明或 extension 了同一个类型」时检查——只有这种情况下，裸标识符才可能
# 被编译器解析成那个类型的 private 成员。属于启发式检查，依赖本仓库 4 空格缩进风格：
#   - 只统计缩进恰好 4 空格的类型成员（嵌套类型成员是 8 空格，不在范围内）；
#   - 修饰符顺序任意（`nonisolated private static func`、`final private func`、
#     `lazy private var`、`internal private(set) var` 都要识别）；
#   - `Self.xxx` / `self.xxx` / `self?.xxx` / `\(xxx())` 插值裸调用都算引用；
#   - 同名成员若还有非 private 重载（例如 internal `foo()` + private `foo(bar:)`），
#     按名字无法区分，跳过以免误报。
# ---------------------------------------------------------------------------

_MODIFIER_TOKEN = (
    r"(?:private|fileprivate|internal|public|open|package|static|final|class|override|mutating|"
    r"nonisolated|isolated|lazy|weak|unowned|dynamic|required|convenience|optional|borrowing|"
    r"consuming|indirect)(?:\([^)]*\))?"
)
_ATTRS = r"(?:@[A-Za-z_]\w*(?:\([^)]*\))?\s+)*"
_TOP_LEVEL_TYPE = re.compile(
    r"^(?:@[A-Za-z_]\w*(?:\([^)]*\))?\s+)*"
    r"(?:(?:private|fileprivate|internal|public|open|package)\s+)?(?:(?:final|indirect)\s+)?"
    r"(?:class|struct|enum|actor|extension|protocol)\s+([A-Za-z_]\w*)"
)
_MEMBER_LINE = re.compile(
    r"^ {4}" + _ATTRS +
    r"(?P<mods>(?:" + _MODIFIER_TOKEN + r"\s+)*)"
    r"(?P<kind>func|var|let|struct|enum|class|actor|typealias|protocol|init|subscript|deinit)\b\s*(?P<rest>.*)$"
)
_MEMBER_DECL_ANY = re.compile(
    r"^ {0,4}" + _ATTRS +
    r"(?P<mods>(?:" + _MODIFIER_TOKEN + r"\s+)*)"
    r"(?P<kind>func|var|let|struct|enum|class|actor|typealias|protocol|init|subscript)\b\s*(?P<rest>.*)$"
)
_MOD_TOKEN = re.compile(r"[a-z]+(?:\([^)]*\))?")
_PRIVATE_SET_STORE_METHODS = (
    "append|insert|remove|removeFirst|removeLast|removeAll|removeValue|updateValue|merge|"
    "formUnion|formIntersection|formSuffix|subtract|sort|reverse|shuffle|reserveCapacity|"
    "withUnsafeMutableBufferPointer"
)


def _scan_private_members(masked: str):
    """返回 (本文件顶层类型/扩展名集合, private 成员, private(set) 属性, 非 private 成员名集合)。"""
    owners: set[str] = set()
    members: list[tuple[str, str, str, str, int]] = []
    private_sets: list[tuple[str, str, int]] = []
    public_members: set[tuple[str, str]] = set()
    current: str | None = None
    for lineno, line in enumerate(masked.splitlines(), 1):
        top = _TOP_LEVEL_TYPE.match(line)
        if top:
            current = top.group(1)
            owners.add(current)
            continue
        if line.startswith("}"):
            current = None
            continue
        if current is None:
            continue
        m = _MEMBER_LINE.match(line)
        if not m:
            continue
        toks = set(_MOD_TOKEN.findall(m.group("mods")))
        kind = m.group("kind")
        if kind in {"init", "deinit", "subscript"}:
            continue
        nm = re.match(r"([A-Za-z_]\w*)", m.group("rest"))
        if not nm:
            continue
        name = nm.group(1)
        if "private" in toks or "fileprivate" in toks:
            vis = "fileprivate" if "fileprivate" in toks else "private"
            members.append((current, vis, kind, name, lineno))
        elif ("private(set)" in toks or "fileprivate(set)" in toks) and kind in {"var", "let"}:
            private_sets.append((current, name, lineno))
        elif kind in {"func", "var", "let"}:
            public_members.add((current, name))
    return owners, members, private_sets, public_members


def check_private_members_cross_file(swift_files: list[Path], root: Path, errors: list[str]) -> None:
    parsed = {}
    for path in swift_files:
        masked = mask_swift(path.read_text(encoding="utf-8"))
        parsed[path] = (masked, *_scan_private_members(masked))

    for path in swift_files:
        _masked, owners, members, private_sets, public_members = parsed[path]
        rel = path.relative_to(root).as_posix()
        others = []
        for other in swift_files:
            if other == path:
                continue
            o_masked, o_owners, _, _, _ = parsed[other]
            if owners & o_owners:
                others.append((other, o_masked, o_owners))
        if not others:
            continue

        for owner, vis, kind, name, decl_line in members:
            if (owner, name) in public_members:
                continue
            word = re.compile(r"(?<![A-Za-z0-9_])" + re.escape(name) + r"(?![A-Za-z0-9_])")
            for other, o_masked, o_owners in others:
                if owner not in o_owners:
                    continue
                hits = [ln for ln, line in enumerate(o_masked.splitlines(), 1) if word.search(line)]
                if not hits:
                    continue
                orel = other.relative_to(root).as_posix()
                sample = ", ".join(str(n) for n in hits[:3]) + ("…" if len(hits) > 3 else "")
                errors.append(
                    f"{orel}:{hits[0]}: 跨文件引用了 {owner} 的 {vis} 成员 '{name}'（声明在 {rel}:{decl_line}；"
                    f"本文件共 {len(hits)} 处：{sample}）。private/fileprivate 仅同文件可见：放宽为 internal，或把使用方移回声明文件"
                )

        for owner, name, decl_line in private_sets:
            if (owner, name) in public_members:
                continue
            prefix = r"(?:(?:self|Self)\s*\??\.\s*)?"
            assign = re.compile(
                r"(?<![A-Za-z0-9_.])" + prefix + re.escape(name)
                + r"\s*(?:=(?!=)|\+=|-=|\*=|/=|%=|\|=|\^=|<<=|>>=|&[+\-*]?=|\?\?=)"
            )
            mutate = re.compile(
                r"(?<![A-Za-z0-9_.])" + prefix + re.escape(name) + r"\s*\.(?:" + _PRIVATE_SET_STORE_METHODS + r")\b"
            )
            for other, o_masked, o_owners in others:
                if owner not in o_owners:
                    continue
                for ln, line in enumerate(o_masked.splitlines(), 1):
                    m = assign.search(line) or mutate.search(line)
                    if not m:
                        continue
                    orel = other.relative_to(root).as_posix()
                    errors.append(
                        f"{orel}:{ln}: 跨文件写入了 {owner} 的 private(set) 属性 '{name}'（'{m.group(0).strip()}'，"
                        f"声明在 {rel}:{decl_line}）。private(set) 的 setter 仅同文件可见：放宽 setter 为 internal(set)，或把写入移回声明文件"
                    )
                    break


def check_private_type_exposure(swift_files: list[Path], root: Path, errors: list[str]) -> None:
    """同文件内：非 private 成员不得在签名里使用 private/fileprivate 类型（顶层或嵌套都算）。
    Swift 会报 'method must be fileprivate because its parameter/result uses a private type'。
    跳过 private 类型自身成员体（其内部隐式 internal 成员合法）；多行签名会拼到 '{' 为止再检查。"""
    for path in swift_files:
        rel = path.relative_to(root).as_posix()
        masked = mask_swift(path.read_text(encoding="utf-8"))
        lines = masked.splitlines()
        depth_before: list[int] = []
        depth = 0
        for line in lines:
            depth_before.append(depth)
            depth += line.count("{") - line.count("}")
        priv_types: dict[str, int] = {}
        hidden_ranges: list[tuple[int, int]] = []
        for lineno, line in enumerate(lines, 1):
            m = _MEMBER_DECL_ANY.match(line)
            if not m:
                continue
            toks = set(_MOD_TOKEN.findall(m.group("mods")))
            if not ({"private", "fileprivate"} & toks):
                continue
            if m.group("kind") not in {"struct", "enum", "class", "actor", "typealias", "protocol"}:
                continue
            nm = re.match(r"([A-Za-z_]\w*)", m.group("rest"))
            if not nm:
                continue
            priv_types.setdefault(nm.group(1), lineno)
            d0 = depth_before[lineno - 1]
            body_end = len(lines)
            for j in range(lineno + 1, len(lines) + 1):
                if depth_before[j - 1] <= d0:
                    body_end = j - 1
                    break
            hidden_ranges.append((lineno, body_end))
        if not priv_types:
            continue
        for lineno, line in enumerate(lines, 1):
            if any(a <= lineno <= b for a, b in hidden_ranges):
                continue
            m = _MEMBER_DECL_ANY.match(line)
            if not m:
                continue
            toks = set(_MOD_TOKEN.findall(m.group("mods")))
            if {"private", "fileprivate", "private(set)", "fileprivate(set)"} & toks:
                continue
            kind = m.group("kind")
            if kind not in {"func", "var", "let", "typealias", "init", "subscript"}:
                continue
            text = m.group("rest")
            if kind in {"func", "init", "subscript"}:
                k = lineno  # 0-based index of the line after `lineno`
                while "{" not in text and k < len(lines) and (k - lineno) < 16:
                    text += " " + lines[k]
                    k += 1
            for tname, tline in priv_types.items():
                if re.search(r"(?<![A-Za-z0-9_])" + re.escape(tname) + r"(?![A-Za-z0-9_])", text):
                    errors.append(
                        f"{rel}:{lineno}: 非 private 的 {kind} 签名里使用了 private 类型 '{tname}'"
                        f"（声明在 {rel}:{tline}）。Swift 要求该成员至少与该类型同可见性：放宽类型为 internal，或把该成员收回 private/同文件使用"
                    )


def find_node(explicit: str | None) -> str | None:
    if explicit and Path(explicit).exists():
        return explicit
    env = os.environ.get("NODE")
    if env and Path(env).exists():
        return env
    found = shutil.which("node")
    if found:
        return found
    for cand in (
        r"C:\Users\Administrator\.dsh\dsh-runtimes\dsh-primary-runtime\dependencies\node\bin\node.exe",
    ):
        if Path(cand).exists():
            return cand
    return None


def check_js(node: str | None, root: Path, errors: list[str], infos: list[str]) -> None:
    js_files = sorted(
        p
        for p in root.rglob("*.mjs")
        if "node_modules" not in p.parts and "_ref" not in p.parts and "vendor" not in p.parts
    ) + sorted(
        p
        for p in root.rglob("*.js")
        if "node_modules" not in p.parts and "_ref" not in p.parts and "vendor" not in p.parts
    )
    if not js_files:
        return
    if not node:
        infos.append(f"SKIP JS：找不到 node，跳过 {len(js_files)} 个 JS 文件")
        return
    for path in js_files:
        rel = path.relative_to(root).as_posix()
        proc = subprocess.run([node, "--check", str(path)], capture_output=True, text=True)
        if proc.returncode != 0:
            detail = (proc.stderr or proc.stdout).strip().splitlines()
            errors.append(f"{rel}: node --check 失败：{detail[-1] if detail else 'unknown'}")


def check_json(root: Path, errors: list[str]) -> None:
    for path in sorted(root.rglob("*.json")):
        if any(part in {"node_modules", "_ref", "vendor", ".git"} for part in path.parts):
            continue
        rel = path.relative_to(root).as_posix()
        try:
            json.loads(path.read_text(encoding="utf-8"))
        except Exception as exc:  # noqa: BLE001
            errors.append(f"{rel}: JSON 解析失败：{exc}")


def check_yaml(root: Path, node: str | None, js_yaml: str | None, errors: list[str], infos: list[str]) -> None:
    yaml_files = [
        p
        for p in sorted(root.rglob("*.yml")) + sorted(root.rglob("*.yaml"))
        if not any(part in {"node_modules", "_ref", "vendor", ".git"} for part in p.parts)
    ]
    if not yaml_files:
        return
    try:
        import yaml  # type: ignore
    except Exception:  # noqa: BLE001
        yaml = None
    if yaml is not None:
        for path in yaml_files:
            rel = path.relative_to(root).as_posix()
            try:
                text = re.sub(r"!!js\s*", "", path.read_text(encoding="utf-8"))
                yaml.safe_load(text)
            except Exception as exc:  # noqa: BLE001
                errors.append(f"{rel}: YAML 解析失败：{exc}")
        return

    if not node:
        infos.append(f"SKIP YAML：无 PyYAML 且找不到 node，跳过 {len(yaml_files)} 个 YAML 文件")
        return
    candidates = []
    if js_yaml:
        candidates.append(js_yaml)
    env_mod = os.environ.get("JS_YAML_MODULE")
    if env_mod:
        candidates.append(env_mod)
    candidates.append("js-yaml")
    candidates.append(str(root / "nodejs-project" / "node_modules" / "js-yaml"))
    candidates.append(
        r"C:\Users\Administrator\AppData\Local\Programs\DeepSeek Harness\resources\app\node_modules\js-yaml"
    )

    script = (
        "const fs=require('fs');let y;for(const m of process.argv.slice(1)){"
        "try{y=require(m);break}catch(e){}}"
        "if(!y){console.error('NO_JS_YAML');process.exit(3)}"
        "for(const f of process.argv.slice(1)){ if(!f.endsWith('.yml')&&!f.endsWith('.yaml'))continue;"
        "try{y.load(fs.readFileSync(f,'utf8').replace(/!!js\\s*/g,''))}catch(e){console.error(f+' :: '+e.message);process.exit(4)}}"
    )
    args = [node, "-e", script, *candidates, *[str(p) for p in yaml_files]]
    proc = subprocess.run(args, capture_output=True, text=True)
    if proc.returncode == 3:
        infos.append(f"SKIP YAML：找不到 PyYAML 或 js-yaml，跳过 {len(yaml_files)} 个 YAML 文件")
    elif proc.returncode != 0:
        errors.append("YAML 解析失败：" + (proc.stderr.strip() or proc.stdout.strip()))
    else:
        infos.append(f"YAML：{len(yaml_files)} 个文件解析通过")


def main() -> int:
    try:
        sys.stdout.reconfigure(encoding="utf-8")
        sys.stderr.reconfigure(encoding="utf-8")
    except Exception:  # noqa: BLE001
        pass
    parser = argparse.ArgumentParser(description="Harness Mobile static checks")
    parser.add_argument("--root", default=None, help="仓库根目录（默认脚本上两级）")
    parser.add_argument("--node", default=None, help="node 可执行文件")
    parser.add_argument("--js-yaml", default=None, help="js-yaml 模块目录")
    args = parser.parse_args()

    root = Path(args.root).resolve() if args.root else Path(__file__).resolve().parents[2]
    errors: list[str] = []
    infos: list[str] = []

    swift_files = sorted(
        p
        for p in root.rglob("*.swift")
        if not any(part in {"node_modules", "_ref", "vendor", ".git", "build", "DerivedData"} for part in p.parts)
    )
    if not swift_files:
        errors.append(f"在 {root} 下没有找到 Swift 文件")
    for path in swift_files:
        check_swift_file(path, root, errors)
    check_top_level_types(swift_files, root, errors)
    check_private_members_cross_file(swift_files, root, errors)
    check_private_type_exposure(swift_files, root, errors)

    node = find_node(args.node)
    check_js(node, root, errors, infos)
    check_json(root, errors)
    check_yaml(root, node, args.js_yaml, errors, infos)

    for line in infos:
        print(f"[INFO] {line}")
    if errors:
        for line in errors:
            print(f"[FAIL] {line}")
        print(f"[FAIL] 静态审查未通过：{len(errors)} 个问题")
        return 1
    print(f"[PASS] 静态审查通过：{len(swift_files)} 个 Swift 文件、JS/JSON/YAML 检查完成")
    return 0


if __name__ == "__main__":
    sys.exit(main())
