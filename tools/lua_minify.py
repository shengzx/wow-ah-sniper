#!/usr/bin/env python3
"""Small, dependency-free Lua whitespace/comment minifier for the release package.

This deliberately does not rename identifiers or rewrite expressions. It only
removes Lua comments and unnecessary whitespace, preserving strings and tokens.
"""
from __future__ import annotations

import argparse
import re
from pathlib import Path


NUMBER = re.compile(
    r"(?:0[xX][0-9A-Fa-f]+|(?:[0-9]+\.(?!\.)[0-9]*|\.[0-9]+|[0-9]+)(?:[eE][+-]?[0-9]+)?)"
)
IDENT_START = re.compile(r"[A-Za-z_]")
IDENT_PART = re.compile(r"[A-Za-z0-9_]")
MULTI = ("...", "..", "==", "~=", "<=", ">=", "::")


def long_bracket(source: str, pos: int):
    if pos >= len(source) or source[pos] != "[":
        return None
    j = pos + 1
    while j < len(source) and source[j] == "=":
        j += 1
    if j < len(source) and source[j] == "[":
        return j - pos - 1, j + 1
    return None


def read_long(source: str, pos: int, eq_count: int):
    closing = "]" + ("=" * eq_count) + "]"
    end = source.find(closing, pos)
    if end < 0:
        raise ValueError(f"未闭合的 Lua 长字符串/长注释，起始偏移 {pos}")
    return end + len(closing)


def tokenize(source: str):
    tokens = []
    i = 0
    n = len(source)
    while i < n:
        ch = source[i]
        if ch.isspace():
            i += 1
            continue

        if source.startswith("--", i):
            bracket = long_bracket(source, i + 2)
            if bracket:
                eq_count, body_start = bracket
                i = read_long(source, body_start, eq_count)
            else:
                end = source.find("\n", i + 2)
                i = n if end < 0 else end + 1
            continue

        bracket = long_bracket(source, i)
        if bracket:
            eq_count, body_start = bracket
            end = read_long(source, body_start, eq_count)
            tokens.append(source[i:end])
            i = end
            continue

        if ch in ("'", '"'):
            quote = ch
            start = i
            i += 1
            while i < n:
                if source[i] == "\\":
                    i += 2
                    continue
                if source[i] == quote:
                    i += 1
                    break
                i += 1
            else:
                raise ValueError(f"未闭合的字符串，起始偏移 {start}")
            tokens.append(source[start:i])
            continue

        if IDENT_START.match(ch):
            start = i
            i += 1
            while i < n and IDENT_PART.match(source[i]):
                i += 1
            tokens.append(source[start:i])
            continue

        if ch.isdigit() or (ch == "." and i + 1 < n and source[i + 1].isdigit()):
            match = NUMBER.match(source, i)
            if match:
                tokens.append(match.group(0))
                i = match.end()
                continue

        op = next((op for op in MULTI if source.startswith(op, i)), None)
        if op:
            tokens.append(op)
            i += len(op)
        else:
            tokens.append(ch)
            i += 1

    return tokens


def needs_space(left: str, right: str) -> bool:
    a = left[-1]
    b = right[0]
    if (IDENT_PART.match(a) or a == ".") and (IDENT_PART.match(b) or b == "."):
        return True
    if (a, b) in {
        ("-", "-"), (".", "."), ("=", "="), ("~", "="),
        ("<", "="), (">", "="), (":", ":"), ("[", "["),
    }:
        return True
    return False


def minify(source: str) -> str:
    tokens = tokenize(source)
    if not tokens:
        return ""
    out = [tokens[0]]
    for token in tokens[1:]:
        if needs_space(out[-1], token):
            out.append(" ")
        out.append(token)
    return "".join(out) + "\n"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("input", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()

    original = args.input.read_text(encoding="utf-8")
    result = minify(original)
    if not result.strip():
        raise SystemExit("混淆结果为空，停止打包")
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(result, encoding="utf-8", newline="\n")
    print(
        f"Lua minified: {len(original)} -> {len(result)} chars "
        f"({100 * (1 - len(result) / max(1, len(original))):.1f}% smaller)"
    )


if __name__ == "__main__":
    main()
