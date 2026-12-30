#!/usr/bin/env python3
"""Dead-link and documentation-hygiene checker for LemmaSwift.

Uses Python 3 standard library only. Validates:
1. Docs/ contains ONLY {README.md, GET_STARTED.md, ARCHITECTURE.md, DESIGN.md,
   SUBSET.md, SEMANTICS.md, ANNOTATIONS.md} and zero subdirectories.
2. Every relative Markdown link (and Starlight site route link under
   site/src/content/docs/) resolves with exact filename case to an existing
   file or directory in the repository, ignoring fenced code blocks and inline
   code spans.
3. Every #anchor fragment on a Markdown link (both intra-file #foo and
   cross-file path.md#foo) matches an actual GitHub-slugged heading in the
   target Markdown file (and Starlight route anchors match Starlight headings).
4. Every #L123 or #L123-L456 line-range fragment on a source-file link lies
   within [1, total_lines] of that target file.
5. Zero references remain in scanned Markdown files, site/astro.config.mjs,
   site/scripts/sync-docs.mjs, or site/public/llms.txt to retired documentation
   paths or routes.
"""

from __future__ import annotations

import argparse
from bisect import bisect_right
import os
from pathlib import Path
import re
import subprocess
import sys
import unicodedata
from urllib.parse import unquote

EXPECTED_DOCS = frozenset(
    {
        "README.md",
        "GET_STARTED.md",
        "ARCHITECTURE.md",
        "DESIGN.md",
        "SUBSET.md",
        "SEMANTICS.md",
        "ANNOTATIONS.md",
    }
)

IGNORED_DIRS = frozenset(
    {
        ".git",
        "node_modules",
        ".build",
        ".astro",
        "dist",
        ".cache",
        ".swiftpm",
        ".vscode",
        "DerivedData",
        ".derivedData",
    }
)

# Synced routes configured in site/scripts/sync-docs.mjs.
SITE_SYNCED_ROUTES = {
    "/project-overview/": "README.md",
    "/project-overview": "README.md",
    "/get-started/": "Docs/GET_STARTED.md",
    "/get-started": "Docs/GET_STARTED.md",
    "/subset/": "Docs/SUBSET.md",
    "/subset": "Docs/SUBSET.md",
    "/annotations/": "Docs/ANNOTATIONS.md",
    "/annotations": "Docs/ANNOTATIONS.md",
    "/semantics/": "Docs/SEMANTICS.md",
    "/semantics": "Docs/SEMANTICS.md",
    "/architecture/": "Docs/ARCHITECTURE.md",
    "/architecture": "Docs/ARCHITECTURE.md",
    "/design/": "Docs/DESIGN.md",
    "/design": "Docs/DESIGN.md",
}

RETIRED_TOKENS = (
    "Docs/archive",
    "Docs/proposals",
    "DESIGN_",
    "CODEBASE_MAP",
    "SEMANTIC_TRANSLATION",
    "DIAGNOSTICS.md",
    "ISSUES.md",
    "ISSUES_FROM_STUDY",
    "PROOF_PATTERNS",
    "SUBSET_TSPL",
    "DOCUMENTATION_DRIFT",
    "ARCHITECTURE1",
    "ARRAY_PREDICATES_ROADMAP",
    "GEN_ROADMAP",
    "LEMMA_SWIFT_DAFNY_PLAN",
    "TALKTIMER_PAIN_POINTS",
    "/semantic-translation/",
    "/diagnostics/",
    "/codebase-map/",
)

EXTERNAL_SCHEMES = ("http://", "https://", "mailto:", "tel:", "data:")

FENCE_OPEN_RE = re.compile(r"^ {0,3}(`{3,}|~{3,})(.*)$")
ATX_HEADING_RE = re.compile(r"^ {0,3}(#{1,6})[ \t]+(.+?)(?:[ \t]+#+)?[ \t]*$")
REF_DEF_RE = re.compile(
    r'^ {0,3}\[([^\]]+)\]:[ \t]*<?([^\s>]+)>?(?:[ \t]+(?:"[^"]*"|\'[^\']*\'|\([^)]*\)))?[ \t]*$'
)
HTML_ANCHOR_RE = re.compile(r"""<a\s+[^>]*?(?:id|name)=["']([^"']+)["']""", re.IGNORECASE)
LINE_RANGE_RE = re.compile(r"^L(\d+)(?:-L(\d+))?$")


class RepoInspector:
    def __init__(self, repo_root: Path) -> None:
        self.repo_root = repo_root.resolve()
        self._dir_entries: dict[Path, set[str]] = {}
        # Cache maps resolved file -> (github_headings, starlight_headings)
        self._headings_cache: dict[Path, tuple[set[str], set[str]]] = {}
        self._line_count_cache: dict[Path, int] = {}
        self.violations: list[tuple[str, int, str]] = []
        self.links_checked = 0
        self.anchors_checked = 0

    def add_violation(self, rel_path: str, line: int, message: str) -> None:
        self.violations.append((rel_path, max(1, line), message))

    def rel_str(self, path: Path) -> str:
        try:
            return path.resolve().relative_to(self.repo_root).as_posix()
        except ValueError:
            return os.path.relpath(path, self.repo_root).replace(os.sep, "/")

    def _listdir_set(self, directory: Path) -> set[str]:
        cached = self._dir_entries.get(directory)
        if cached is None:
            try:
                cached = set(os.listdir(directory))
            except OSError:
                cached = set()
            self._dir_entries[directory] = cached
        return cached

    def exists_exact_case(self, target: Path) -> bool:
        norm_rel = os.path.normpath(os.path.relpath(target, self.repo_root))
        if norm_rel == ".." or norm_rel.startswith(".." + os.sep):
            return False
        if norm_rel == ".":
            return self.repo_root.is_dir()
        cur = self.repo_root
        for part in Path(norm_rel).parts:
            if not cur.is_dir() or part not in self._listdir_set(cur):
                return False
            cur = cur / part
        return True

    def count_lines(self, path: Path) -> int:
        resolved = path.resolve()
        cached = self._line_count_cache.get(resolved)
        if cached is None:
            text = resolved.read_text(encoding="utf-8", errors="replace")
            cached = len(text.splitlines())
            self._line_count_cache[resolved] = cached
        return cached

    def headings_of(self, md_path: Path, *, for_starlight: bool = False) -> set[str]:
        resolved = md_path.resolve()
        cached = self._headings_cache.get(resolved)
        if cached is None:
            text = resolved.read_text(encoding="utf-8")
            gh_headings, sl_headings, _ = parse_markdown(text)
            cached = (gh_headings, sl_headings)
            self._headings_cache[resolved] = cached
        return cached[1] if for_starlight else cached[0]

    def _is_site_content_doc(self, path: Path) -> bool:
        site_docs = self.repo_root / "site" / "src" / "content" / "docs"
        try:
            path.resolve().relative_to(site_docs.resolve())
            return True
        except ValueError:
            return False

    def _site_gitignored_rel_paths(self) -> set[str]:
        """Parse site/.gitignore so generated site pages are skipped even outside .git."""
        ignored: set[str] = set()
        site_gitignore = self.repo_root / "site" / ".gitignore"
        if site_gitignore.is_file():
            for raw_line in site_gitignore.read_text(encoding="utf-8").splitlines():
                entry = raw_line.strip()
                if not entry or entry.startswith("#") or entry.startswith("!"):
                    continue
                clean = entry.strip("/")
                if "/" in clean or clean.endswith(".md"):
                    ignored.add(f"site/{clean}")
        # Always skip the 7 generated sync-docs outputs as well.
        for synced_out in (
            "project-overview.md",
            "get-started.md",
            "subset.md",
            "annotations.md",
            "semantics.md",
            "architecture.md",
            "design.md",
        ):
            ignored.add(f"site/src/content/docs/{synced_out}")
        return ignored

    def _filter_git_ignored(self, candidates: list[Path]) -> list[Path]:
        site_ignored = self._site_gitignored_rel_paths()
        filtered: list[Path] = []
        for p in candidates:
            rel = self.rel_str(p)
            if rel in site_ignored or any(rel.startswith(prefix + "/") for prefix in site_ignored):
                continue
            filtered.append(p)

        if not filtered or not (self.repo_root / ".git").exists():
            return filtered

        try:
            rel_inputs = "\n".join(self.rel_str(p) for p in filtered) + "\n"
            proc = subprocess.run(
                ["git", "-C", str(self.repo_root), "check-ignore", "--stdin"],
                input=rel_inputs,
                capture_output=True,
                text=True,
                check=False,
            )
            if proc.returncode in (0, 1):
                git_ignored = {line.strip() for line in proc.stdout.splitlines() if line.strip()}
                if git_ignored:
                    filtered = [p for p in filtered if self.rel_str(p) not in git_ignored]
        except OSError:
            pass

        return filtered

    def collect_markdown_files(self) -> list[Path]:
        found: list[Path] = []
        for dirpath, dirnames, filenames in os.walk(self.repo_root):
            dirnames[:] = sorted(d for d in dirnames if d not in IGNORED_DIRS)
            cur = Path(dirpath)
            for fname in sorted(filenames):
                if fname.endswith(".md"):
                    found.append(cur / fname)
        return self._filter_git_ignored(sorted(found, key=self.rel_str))

    def check_docs_directory(self) -> None:
        docs_dir = self.repo_root / "Docs"
        if not docs_dir.is_dir() or "Docs" not in self._listdir_set(self.repo_root):
            self.add_violation("Docs", 1, "missing Docs/ directory")
            return

        actual_files: set[str] = set()
        for entry in sorted(docs_dir.iterdir(), key=lambda p: p.name):
            if entry.name == ".DS_Store" and entry.is_file():
                continue
            rel = f"Docs/{entry.name}"
            if entry.is_dir():
                self.add_violation(
                    rel,
                    1,
                    "unexpected subdirectory in Docs/ (Docs/ must contain zero subdirectories)",
                )
            elif entry.name not in EXPECTED_DOCS:
                expected_list = ", ".join(sorted(EXPECTED_DOCS))
                self.add_violation(
                    rel,
                    1,
                    f"unexpected file in Docs/ (allowed files: {expected_list})",
                )
            else:
                actual_files.add(entry.name)

        for required in sorted(EXPECTED_DOCS):
            if required not in actual_files:
                self.add_violation(
                    f"Docs/{required}",
                    1,
                    f"missing required documentation file Docs/{required}",
                )

    def check_retired_references(self, files_to_scan: list[Path]) -> None:
        extra_paths = [
            self.repo_root / "site" / "astro.config.mjs",
            self.repo_root / "site" / "scripts" / "sync-docs.mjs",
            self.repo_root / "site" / "public" / "llms.txt",
        ]
        seen: set[Path] = set()
        targets: list[Path] = []
        for p in [*files_to_scan, *extra_paths]:
            if p.is_file():
                rp = p.resolve()
                if rp not in seen:
                    seen.add(rp)
                    targets.append(p)

        for path in sorted(targets, key=self.rel_str):
            rel = self.rel_str(path)
            lines = path.read_text(encoding="utf-8").splitlines()
            for idx, line in enumerate(lines, start=1):
                for token in RETIRED_TOKENS:
                    if token in line:
                        self.add_violation(
                            rel,
                            idx,
                            f"reference to retired documentation path or route '{token}'",
                        )

    def resolve_site_route(self, route_path: str) -> Path | None:
        if route_path in SITE_SYNCED_ROUTES:
            return self.repo_root / SITE_SYNCED_ROUTES[route_path]

        docs_root = self.repo_root / "site" / "src" / "content" / "docs"
        public_root = self.repo_root / "site" / "public"

        if route_path == "/":
            return docs_root / "index.md"

        stripped = route_path.strip("/")
        if not stripped:
            return docs_root / "index.md"

        candidates = [
            docs_root / f"{stripped}.md",
            docs_root / stripped / "index.md",
            public_root / stripped,
        ]
        for cand in candidates:
            if self.exists_exact_case(cand) and cand.is_file():
                return cand
        return None

    def check_markdown_links(self, md_path: Path) -> None:
        rel_src = self.rel_str(md_path)
        text = md_path.read_text(encoding="utf-8")
        is_site_doc = self._is_site_content_doc(md_path)
        gh_headings, sl_headings, links = parse_markdown(text)
        self._headings_cache[md_path.resolve()] = (gh_headings, sl_headings)
        own_headings = sl_headings if is_site_doc else gh_headings

        for line_num, raw_dest in links:
            self.links_checked += 1
            dest = raw_dest.strip()
            if not dest:
                self.add_violation(rel_src, line_num, "empty Markdown link destination")
                continue

            if dest.startswith(EXTERNAL_SCHEMES):
                continue

            if "#" in dest:
                path_part, frag_part = dest.split("#", 1)
            else:
                path_part, frag_part = dest, None

            # Intra-file anchor link: #heading-slug
            if path_part == "":
                self.anchors_checked += 1
                anchor = unquote(frag_part or "")
                if not anchor:
                    self.add_violation(rel_src, line_num, f"empty anchor fragment in '{raw_dest}'")
                elif anchor not in own_headings:
                    self.add_violation(
                        rel_src,
                        line_num,
                        f"broken intra-file heading anchor '#{anchor}'",
                    )
                continue

            # Root-relative link: /route/
            if path_part.startswith("/"):
                if not is_site_doc:
                    self.add_violation(
                        rel_src,
                        line_num,
                        f"root-relative link '{raw_dest}' is not valid in repository Markdown; use a relative path",
                    )
                    continue

                target = self.resolve_site_route(unquote(path_part))
                if target is None or not self.exists_exact_case(target):
                    self.add_violation(
                        rel_src,
                        line_num,
                        f"broken site route link '{raw_dest}'",
                    )
                    continue

                if frag_part is not None:
                    self._validate_target_fragment(
                        rel_src,
                        line_num,
                        raw_dest,
                        target,
                        frag_part,
                        for_starlight=True,
                    )
                continue

            # Relative repository file/directory link
            if "?" in path_part:
                path_part = path_part.split("?", 1)[0]
            unquoted_rel = unquote(path_part)
            target = md_path.parent / unquoted_rel

            if not self.exists_exact_case(target):
                attempted = os.path.normpath(os.path.relpath(target, self.repo_root)).replace(
                    os.sep, "/"
                )
                self.add_violation(
                    rel_src,
                    line_num,
                    f"broken relative link '{raw_dest}' (target '{attempted}' does not exist)",
                )
                continue

            if frag_part is not None:
                self._validate_target_fragment(
                    rel_src,
                    line_num,
                    raw_dest,
                    target,
                    frag_part,
                    for_starlight=False,
                )

    def _validate_target_fragment(
        self,
        rel_src: str,
        line_num: int,
        raw_dest: str,
        target: Path,
        frag_part: str,
        *,
        for_starlight: bool,
    ) -> None:
        self.anchors_checked += 1
        anchor = unquote(frag_part)
        rel_target = self.rel_str(target)

        if not anchor:
            self.add_violation(rel_src, line_num, f"empty anchor fragment in '{raw_dest}'")
            return

        if target.is_dir():
            self.add_violation(
                rel_src,
                line_num,
                f"cannot attach fragment '#{anchor}' to directory link '{raw_dest}'",
            )
            return

        if target.suffix.lower() == ".md":
            target_headings = self.headings_of(target, for_starlight=for_starlight)
            if anchor not in target_headings:
                self.add_violation(
                    rel_src,
                    line_num,
                    f"broken heading anchor '#{anchor}' in '{raw_dest}' (not found in {rel_target})",
                )
            return

        match = LINE_RANGE_RE.match(anchor)
        if not match:
            self.add_violation(
                rel_src,
                line_num,
                f"invalid source-file fragment '#{anchor}' in '{raw_dest}' (expected #L123 or #L123-L456)",
            )
            return

        start_line = int(match.group(1))
        end_line = int(match.group(2)) if match.group(2) is not None else start_line
        total_lines = self.count_lines(target)
        if start_line < 1 or end_line < start_line or end_line > total_lines:
            self.add_violation(
                rel_src,
                line_num,
                f"line-range fragment '#{anchor}' in '{raw_dest}' out of range for {rel_target} (1..{total_lines})",
            )


class GitHubSlugger:
    """Replicates github-slugger heading anchor generation."""

    def __init__(self) -> None:
        self._counts: dict[str, int] = {}

    def slug(self, raw_heading: str) -> str:
        plain = strip_inline_markdown(raw_heading).strip().lower()
        chars: list[str] = []
        for ch in plain:
            if ch in (" ", "-", "_"):
                chars.append(ch)
            elif unicodedata.category(ch)[0] in ("L", "N"):
                chars.append(ch)
        base = "".join(chars).replace(" ", "-")
        count = self._counts.get(base, 0)
        self._counts[base] = count + 1
        return base if count == 0 else f"{base}-{count}"


def strip_inline_markdown(text: str) -> str:
    """Extract visible text from inline Markdown constructs for heading slugging."""
    out: list[str] = []
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        if ch == "\\" and i + 1 < n:
            out.append(text[i + 1])
            i += 2
            continue
        if ch == "`":
            tick_end = i
            while tick_end < n and text[tick_end] == "`":
                tick_end += 1
            ticks = tick_end - i
            close = find_closing_backticks(text, tick_end, ticks)
            if close != -1:
                out.append(text[tick_end:close])
                i = close + ticks
                continue
            out.append(text[i:tick_end])
            i = tick_end
            continue
        if ch == "!" and i + 1 < n and text[i + 1] == "[":
            parsed = parse_bracket_and_dest(text, i + 1)
            if parsed is not None:
                label, after_idx = parsed
                out.append(strip_inline_markdown(label))
                i = after_idx
                continue
        if ch == "[":
            parsed = parse_bracket_and_dest(text, i)
            if parsed is not None:
                label, after_idx = parsed
                out.append(strip_inline_markdown(label))
                i = after_idx
                continue
        if ch == "<":
            tag_close = text.find(">", i + 1)
            if tag_close != -1:
                i = tag_close + 1
                continue
        out.append(ch)
        i += 1

    rendered = "".join(out)
    # Strip standalone emphasis underscores while preserving intraword foo_bar underscores.
    rendered = re.sub(r"(?<!\w)_{1,2}([^_\n]+?)_{1,2}(?!\w)", r"\1", rendered)
    return rendered


def find_closing_backticks(text: str, start: int, ticks: int) -> int:
    i = start
    n = len(text)
    while i < n:
        if text[i] == "\n" and i + 1 < n and text[i + 1] == "\n":
            return -1
        if text[i] == "`":
            end = i
            while end < n and text[end] == "`":
                end += 1
            if end - i == ticks:
                return i
            i = end
        else:
            i += 1
    return -1


def find_closing_bracket(text: str, open_bracket_idx: int) -> int:
    """Find matching ']' for '[' at open_bracket_idx, honoring escapes and code spans."""
    assert text[open_bracket_idx] == "["
    depth = 1
    i = open_bracket_idx + 1
    n = len(text)
    while i < n:
        ch = text[i]
        if ch == "\n" and i + 1 < n and text[i + 1] == "\n":
            return -1
        if ch == "\\" and i + 1 < n:
            i += 2
            continue
        if ch == "`":
            end = i
            while end < n and text[end] == "`":
                end += 1
            ticks = end - i
            close = find_closing_backticks(text, end, ticks)
            if close != -1:
                i = close + ticks
                continue
            i = end
            continue
        if ch == "[":
            depth += 1
        elif ch == "]":
            depth -= 1
            if depth == 0:
                return i
        i += 1
    return -1


def parse_paren_destination(text: str, open_paren_idx: int) -> tuple[str, int] | None:
    """Parse `(dest "optional title")` starting at `(`; return (dest, index_after_close_paren)."""
    assert text[open_paren_idx] == "("
    n = len(text)
    i = open_paren_idx + 1
    while i < n and text[i] in (" ", "\t", "\n"):
        if text[i] == "\n" and i + 1 < n and text[i + 1] == "\n":
            return None
        i += 1
    if i >= n:
        return None
    if text[i] == ")":
        return ("", i + 1)

    if text[i] == "<":
        i += 1
        dest_chars: list[str] = []
        while i < n and text[i] != ">":
            if text[i] == "\n":
                return None
            if text[i] == "\\" and i + 1 < n:
                dest_chars.append(text[i + 1])
                i += 2
                continue
            dest_chars.append(text[i])
            i += 1
        if i >= n or text[i] != ">":
            return None
        i += 1
        dest = "".join(dest_chars)
    else:
        dest_chars = []
        paren_depth = 0
        while i < n:
            ch = text[i]
            if ch in (" ", "\t", "\n"):
                break
            if ch == "\\" and i + 1 < n:
                dest_chars.append(text[i + 1])
                i += 2
                continue
            if ch == "(":
                paren_depth += 1
                dest_chars.append(ch)
            elif ch == ")":
                if paren_depth == 0:
                    break
                paren_depth -= 1
                dest_chars.append(ch)
            else:
                dest_chars.append(ch)
            i += 1
        dest = "".join(dest_chars)

    # Optional whitespace + optional title before closing ')'
    while i < n and text[i] in (" ", "\t", "\n"):
        if text[i] == "\n" and i + 1 < n and text[i + 1] == "\n":
            return None
        i += 1
    if i < n and text[i] in ('"', "'", "("):
        quote = ")" if text[i] == "(" else text[i]
        i += 1
        while i < n and text[i] != quote:
            if text[i] == "\\" and i + 1 < n:
                i += 2
                continue
            i += 1
        if i >= n or text[i] != quote:
            return None
        i += 1
        while i < n and text[i] in (" ", "\t", "\n"):
            i += 1

    if i >= n or text[i] != ")":
        return None
    return (dest, i + 1)


def parse_bracket_and_dest(text: str, open_bracket_idx: int) -> tuple[str, int] | None:
    close_bracket = find_closing_bracket(text, open_bracket_idx)
    if close_bracket == -1:
        return None
    if close_bracket + 1 >= len(text) or text[close_bracket + 1] != "(":
        return None
    dest_parsed = parse_paren_destination(text, close_bracket + 1)
    if dest_parsed is None:
        return None
    _, after_idx = dest_parsed
    return (text[open_bracket_idx + 1 : close_bracket], after_idx)


def mask_html_comments_outside_code(text: str) -> str:
    """Replace HTML comments outside inline code spans with spaces, keeping newlines."""
    out: list[str] = []
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        if ch == "\\" and i + 1 < n:
            out.append(text[i : i + 2])
            i += 2
            continue
        if ch == "`":
            end = i
            while end < n and text[end] == "`":
                end += 1
            ticks = end - i
            close = find_closing_backticks(text, end, ticks)
            if close != -1:
                out.append(text[i : close + ticks])
                i = close + ticks
                continue
            out.append(text[i:end])
            i = end
            continue
        if text.startswith("<!--", i):
            close_comment = text.find("-->", i + 4)
            end_comment = n if close_comment == -1 else close_comment + 3
            out.append("".join("\n" if c == "\n" else " " for c in text[i:end_comment]))
            i = end_comment
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def parse_markdown(text: str) -> tuple[set[str], set[str], list[tuple[int, str]]]:
    """Return (github_headings, starlight_headings, [(line_number, link_destination), ...])."""
    gh_slugger = GitHubSlugger()
    sl_slugger = GitHubSlugger()
    gh_headings: set[str] = set()
    # Starlight renders the page title as <h1 id="_top"> rather than a slugged H1 anchor.
    sl_headings: set[str] = {"_top"}
    links: list[tuple[int, str]] = []
    ref_defs: dict[str, str] = {}

    raw_lines = text.splitlines(keepends=True)
    masked_lines: list[str] = []

    idx = 0
    total_lines = len(raw_lines)
    has_frontmatter = False

    # Strip YAML frontmatter lines (preserving line numbering).
    if total_lines > 0 and raw_lines[0].rstrip("\r\n") == "---":
        end_fm = -1
        for j in range(1, total_lines):
            if raw_lines[j].rstrip("\r\n") == "---":
                end_fm = j
                break
        if end_fm != -1:
            has_frontmatter = True
            for j in range(0, end_fm + 1):
                masked_lines.append("\n" if raw_lines[j].endswith("\n") else "")
            idx = end_fm + 1

    in_fence = False
    fence_char = ""
    fence_len = 0

    while idx < total_lines:
        line = raw_lines[idx]
        stripped_nl = line.rstrip("\r\n")
        nl = "\n" if line.endswith("\n") else ""

        if not in_fence:
            fm = FENCE_OPEN_RE.match(stripped_nl)
            if fm:
                marker, info = fm.group(1), fm.group(2)
                # Backtick fence info strings cannot contain backticks per CommonMark.
                if marker[0] != "`" or "`" not in info:
                    in_fence = True
                    fence_char = marker[0]
                    fence_len = len(marker)
                    masked_lines.append(nl)
                    idx += 1
                    continue
        else:
            close_re = re.compile(rf"^ {{0,3}}{re.escape(fence_char)}{{{fence_len},}}[ \t]*$")
            if close_re.match(stripped_nl):
                in_fence = False
                fence_char = ""
                fence_len = 0
            masked_lines.append(nl)
            idx += 1
            continue

        masked_lines.append(stripped_nl + nl)
        idx += 1

    cleaned = mask_html_comments_outside_code("".join(masked_lines))
    cleaned_lines = cleaned.splitlines(keepends=True)

    # First pass over non-fenced lines: collect headings, HTML anchors, and ref link defs.
    # Note: sync-docs.mjs strips a leading `# Title` H1 when converting repo docs into Starlight
    # pages (if it is the first non-empty line), so Starlight pages do not carry that H1 slug.
    saw_nonempty_body_line = has_frontmatter
    body_lines_for_inline: list[str] = []
    for line_no, line in enumerate(cleaned_lines, start=1):
        stripped_nl = line.rstrip("\r\n")
        nl = "\n" if line.endswith("\n") else ""

        hm = ATX_HEADING_RE.match(stripped_nl)
        if hm:
            hashes, heading_body = hm.group(1), hm.group(2)
            gh_headings.add(gh_slugger.slug(heading_body))
            is_stripped_leading_h1 = not saw_nonempty_body_line and len(hashes) == 1
            if not is_stripped_leading_h1:
                sl_headings.add(sl_slugger.slug(heading_body))
            saw_nonempty_body_line = True
        elif stripped_nl.strip():
            saw_nonempty_body_line = True

        for am in HTML_ANCHOR_RE.finditer(stripped_nl):
            gh_headings.add(am.group(1))
            sl_headings.add(am.group(1))

        rm = REF_DEF_RE.match(stripped_nl)
        if rm:
            ref_key = rm.group(1).strip().lower()
            ref_dest = rm.group(2).strip()
            ref_defs[ref_key] = ref_dest
            links.append((line_no, ref_dest))
            body_lines_for_inline.append(nl)
            continue

        body_lines_for_inline.append(stripped_nl + nl)

    inline_doc = "".join(body_lines_for_inline)

    # Precompute newline offsets for O(log N) 1-based line lookup.
    newline_offsets: list[int] = []
    for pos, ch in enumerate(inline_doc):
        if ch == "\n":
            newline_offsets.append(pos)

    def line_at(offset: int) -> int:
        return bisect_right(newline_offsets, offset) + 1

    # Second pass: character-level inline link & code-span scanner.
    pending_ref_uses: list[tuple[int, str, int]] = []
    i = 0
    n = len(inline_doc)
    while i < n:
        ch = inline_doc[i]
        if ch == "\\" and i + 1 < n:
            i += 2
            continue
        if ch == "`":
            end = i
            while end < n and inline_doc[end] == "`":
                end += 1
            ticks = end - i
            close = find_closing_backticks(inline_doc, end, ticks)
            if close != -1:
                i = close + ticks
                continue
            i = end
            continue
        if ch == "!" and i + 1 < n and inline_doc[i + 1] == "[":
            open_b = i + 1
            link_line = line_at(i)
        elif ch == "[":
            open_b = i
            link_line = line_at(i)
        else:
            i += 1
            continue

        close_b = find_closing_bracket(inline_doc, open_b)
        if close_b == -1:
            i = open_b + 1
            continue

        # Inline link `[label](dest)`
        if close_b + 1 < n and inline_doc[close_b + 1] == "(":
            dest_parsed = parse_paren_destination(inline_doc, close_b + 1)
            if dest_parsed is not None:
                dest, after_idx = dest_parsed
                links.append((link_line, dest))
                i = after_idx
                continue

        # Reference link `[label][ref]` or `[label][]`
        if close_b + 1 < n and inline_doc[close_b + 1] == "[":
            close_ref = find_closing_bracket(inline_doc, close_b + 1)
            if close_ref != -1:
                raw_ref = inline_doc[close_b + 2 : close_ref].strip()
                label_text = inline_doc[open_b + 1 : close_b].strip()
                ref_key = (raw_ref or label_text).lower()
                pending_ref_uses.append((link_line, ref_key, close_ref + 1))
                i = close_ref + 1
                continue

        i = open_b + 1

    for ref_line, ref_key, _ in pending_ref_uses:
        if ref_key not in ref_defs:
            links.append((ref_line, f"__unresolved_reference__:{ref_key}"))

    return gh_headings, sl_headings, links


def run_checks(repo_root: Path) -> int:
    inspector = RepoInspector(repo_root)
    inspector.check_docs_directory()
    md_files = inspector.collect_markdown_files()
    inspector.check_retired_references(md_files)
    for md_file in md_files:
        inspector.check_markdown_links(md_file)

    if inspector.violations:
        for rel_path, line_num, msg in sorted(
            inspector.violations, key=lambda item: (item[0], item[1], item[2])
        ):
            print(f"{rel_path}:{line_num}: {msg}", file=sys.stderr)
        print(
            f"check-doc-links: FAILED ({len(inspector.violations)} violation(s) across "
            f"{len(md_files)} Markdown files)",
            file=sys.stderr,
        )
        return 1

    print(
        f"check-doc-links: OK ({len(md_files)} Markdown files, "
        f"{inspector.links_checked} links, {inspector.anchors_checked} fragments checked; "
        f"0 violations)"
    )
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Verify repository documentation hygiene, relative links, heading anchors, and line-range fragments."
    )
    parser.add_argument(
        "--root",
        type=Path,
        default=Path(__file__).resolve().parent.parent,
        help="Repository root directory (defaults to parent of scripts/).",
    )
    args = parser.parse_args(argv)
    return run_checks(args.root)


if __name__ == "__main__":
    sys.exit(main())
