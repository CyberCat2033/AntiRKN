#!/usr/bin/env python3
"""One-off rename of the product AntiRKN -> TunHub (see docs/rebrand-tunhub.md).

Default is a dry run: it prints what would change and writes nothing.

    python3 tool/rebrand.py            # dry run, summary
    python3 tool/rebrand.py --verbose  # dry run, every changed file
    python3 tool/rebrand.py --apply    # rewrite contents, git mv, git rm history
    python3 tool/rebrand.py --check    # exit 1 if any old name is left (guard)

Idempotent: a second --apply changes nothing, so it can be rerun after a
branch with new occurrences is merged. Lines containing the marker
``rebrand-legacy`` are transition code written by hand and are kept verbatim.
The script and its plan are temporary and are deleted in the cleanup stage.
"""
from __future__ import annotations

import argparse
import collections
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MARKER = 'rebrand-legacy'
STEM = re.compile(r'anti[-_ ]?rkn', re.IGNORECASE)

# Exact replacements that the generic table would get wrong; applied first.
FILE_RULES = {
    'apps/manager/windows/runner/Runner.rc': [
        ('"FileDescription", "antirkn_manager"', '"FileDescription", "TunHub"'),
        ('"ProductName", "antirkn_manager"', '"ProductName", "TunHub"'),
    ],
    'apps/manager/windows/runner/main.cpp': [
        ('L"antirkn_manager"', 'L"TunHub"'),
    ],
    # The magic is spelled as bytes, so the generic table would only change
    # the comment. Old backups are accepted by a hand-written legacy constant.
    'packages/storage/lib/src/backup_envelope.dart': [
        ('[65, 110, 116, 105, 82, 75, 78, 66]; // AntiRKNB',
         '[84, 117, 110, 72, 117, 98, 66, 75]; // TunHubBK'),
    ],
}

# Ordered: longer and more specific forms first. Used for contents and paths.
GENERIC = [
    ('org.antirkn.antirkn_manager', 'org.tunhub.manager'),  # Android/Linux app id
    ('org/antirkn/antirkn_manager', 'org/tunhub/manager'),  # Kotlin/Java package dirs
    ('org_antirkn_antirkn_1manager', 'org_tunhub_manager'),  # JNI symbol (_1 is '_')
    ('antirkn_manager', 'tunhub'),                          # Dart package, binary, exe
    ('AntiRKN', 'TunHub'),
    ('AntiRkn', 'TunHub'),                                  # AntiRknApp
    ('Antirkn', 'TunHub'),                                  # _AntirknSources
    ('ANTIRKN', 'TUNHUB'),
    ('antirkn', 'tunhub'),
]

# Never rewritten: facts about what is already installed on servers, files
# that are regenerated or recomputed, and this rebrand's own tooling.
KEEP_EXACT = {
    'tool/rebrand.py',
    'docs/rebrand-tunhub.md',
    'docs/rebrand-gcloud.sh',
    'schemas/runner-release-lock.json',  # recomputed, docs/PROJECT_MAP.md §4
    'packages/ssh_transport/lib/src/runner_bundle.g.dart',  # tool/generate_runner.py
}
KEEP_PATTERNS = [
    re.compile(r'schemas/runner-predecessor(-v\d+)?\.json'),
]

# Historical material removed instead of edited; Git history keeps it.
DELETE_EXACT = [
    'AUDIT_PROMPT.md', 'AUDIT_REPORT.md', 'FIX_PROMPT.md', 'UI45_RUNNER_PROMPT.md',
    'UI_AUDIT_REPORT.md', 'UI_FIX_PROMPT.md', 'ui_audit_and_redesign.html',
]
DELETE_DIRS = ['docs/evidence/']  # tools still write their reports here
EVIDENCE_IGNORE = 'docs/evidence/.gitignore'
EVIDENCE_IGNORE_BODY = '# Local verification reports; not committed.\n*\n!.gitignore\n'

# Not replaced automatically, only reported for a human decision.
REVIEW = [
    ('Cyrillic РКН', re.compile(r'РКН')),
    ('link to deleted history', re.compile(
        r'docs/evidence/|AUDIT_PROMPT|AUDIT_REPORT|FIX_PROMPT|UI45_RUNNER_PROMPT|'
        r'UI_AUDIT_REPORT|UI_FIX_PROMPT|ui_audit_and_redesign')),
]


def git(*args: str) -> str:
    return subprocess.run(['git', *args], cwd=ROOT, check=True, text=True,
                          capture_output=True, timeout=120).stdout


def local_doc(path: str) -> bool:
    """Ignored files that are still the project's own text: agent docs,
    docs/ (PROJECT_MAP, ADR, reports, progress) and root *.md."""
    if '__pycache__' in path:
        return False
    return path.startswith('docs/') or ('/' not in path and path.endswith('.md'))


def candidates() -> list[str]:
    tracked = git('ls-files', '-z').split('\0')
    untracked = git('ls-files', '-z', '--others', '--exclude-standard').split('\0')
    ignored = [p for p in git('ls-files', '-z', '--others', '--ignored',
                              '--exclude-standard').split('\0') if local_doc(p)]
    return sorted({p for p in tracked + untracked + ignored
                   if p and (ROOT / p).is_file()})


def kept(path: str) -> bool:
    return path in KEEP_EXACT or any(p.fullmatch(path) for p in KEEP_PATTERNS)


def deleted(path: str) -> bool:
    if path == EVIDENCE_IGNORE:
        return False
    return path in DELETE_EXACT or any(path.startswith(d) for d in DELETE_DIRS)


def rename(text: str, path: str | None = None) -> str:
    for old, new in FILE_RULES.get(path, []) if path else []:
        text = text.replace(old, new)
    for old, new in GENERIC:
        text = text.replace(old, new)
    return text


def rewrite(text: str, path: str) -> str:
    # splitlines(keepends) keeps \r\n and a missing final newline intact.
    return ''.join(line if MARKER in line else rename(line, path)
                   for line in text.splitlines(keepends=True))


def read_text(path: str) -> str | None:
    data = (ROOT / path).read_bytes()
    if b'\0' in data:
        return None
    try:
        return data.decode('utf-8')
    except UnicodeDecodeError:
        return None


def plan():
    edits, moves, removals, binary = {}, {}, [], []
    tracked = set(git('ls-files', '-z').split('\0'))
    for path in candidates():
        if deleted(path):
            removals.append(path)
            continue
        if kept(path):
            continue
        text = read_text(path)
        if text is None:
            if STEM.search((ROOT / path).read_bytes().decode('latin-1')):
                binary.append(path)
            continue
        new_text = rewrite(text, path)
        if new_text != text:
            edits[path] = (text, new_text)
        new_path = rename(path)
        if new_path != path:
            moves[path] = new_path
    targets = collections.Counter(moves.values())
    clashes = [t for t, n in targets.items() if n > 1 or (ROOT / t).exists()]
    return edits, moves, removals, binary, clashes, tracked


def leftovers():
    """Old names that a rerun would not remove (excluded files, legacy lines)."""
    found = collections.defaultdict(int)
    review = collections.defaultdict(list)
    for path in candidates():
        if deleted(path) or path in ('tool/rebrand.py', 'docs/rebrand-tunhub.md', 'docs/rebrand-gcloud.sh'):
            continue
        text = read_text(path)
        if text is None:
            continue
        for number, line in enumerate(text.splitlines(), 1):
            if STEM.search(line):
                key = path
                if MARKER in line:
                    key = 'lines marked ' + MARKER
                elif KEEP_PATTERNS[0].fullmatch(path):
                    key = 'schemas/runner-predecessor-*.json'
                found[key] += 1
            for label, pattern in REVIEW:
                if pattern.search(line):
                    review[label].append(f'{path}:{number}')
    return found, review


def summary(edits, moves, removals, binary, clashes, verbose):
    lines = sum(1 for a, b in edits.values()
                for x, y in zip(a.splitlines(), b.splitlines()) if x != y)
    print(f'Content: {len(edits)} files, {lines} lines')
    by_dir = collections.Counter('/'.join(p.split('/')[:2]) for p in edits)
    for directory, count in by_dir.most_common(15):
        print(f'  {count:4}  {directory}')
    if verbose:
        for path in edits:
            print(f'    edit {path}')
    print(f'Renames: {len(moves)}')
    for old, new in moves.items():
        print(f'  {old}\n    -> {new}')
    print(f'Deletions (history): {len(removals)} files')
    if verbose:
        for path in removals:
            print(f'    rm {path}')
    if binary:
        print('Binary files with the old name (not touched, fix by hand):')
        for path in binary:
            print(f'  {path}')
    if clashes:
        print('RENAME CLASH, nothing will be applied:')
        for path in clashes:
            print(f'  {path}')


def apply(edits, moves, removals, tracked):
    for path in removals:
        if path in tracked:
            git('rm', '-q', '--', path)
        else:
            (ROOT / path).unlink()
    ignore = ROOT / EVIDENCE_IGNORE
    if removals and not ignore.exists():
        ignore.parent.mkdir(parents=True, exist_ok=True)
        ignore.write_text(EVIDENCE_IGNORE_BODY)
    for path, (_, new_text) in edits.items():
        (ROOT / path).write_bytes(new_text.encode('utf-8'))
    for old, new in moves.items():
        (ROOT / new).parent.mkdir(parents=True, exist_ok=True)
        if old in tracked:
            git('mv', '--', old, new)
        else:
            (ROOT / old).rename(ROOT / new)
        parent = (ROOT / old).parent
        while parent != ROOT and parent.is_dir() and not any(parent.iterdir()):
            parent.rmdir()  # e.g. the emptied kotlin/org/antirkn/antirkn_manager
            parent = parent.parent


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--apply', action='store_true')
    mode.add_argument('--check', action='store_true')
    parser.add_argument('--verbose', action='store_true')
    args = parser.parse_args()

    edits, moves, removals, binary, clashes, tracked = plan()
    if args.check:
        pending = len(edits) + len(moves) + len(removals) + len(binary)
        if pending:
            print(f'rebrand: {pending} files still carry the old name '
                  '(run tool/rebrand.py for details)')
        return 1 if pending else 0

    summary(edits, moves, removals, binary, clashes, args.verbose)
    if clashes:
        return 1
    if args.apply:
        apply(edits, moves, removals, tracked)
        print('Applied.')
    else:
        print('Dry run: nothing written. Use --apply.')

    found, review = leftovers()
    if args.apply:
        print('Left with the old name (expected: excluded files, legacy lines):')
        for path, count in sorted(found.items()):
            print(f'  {count:5}  {path}')
    for label, places in review.items():
        print(f'Review by hand — {label}: {len(places)}')
        for place in places[:40]:
            print(f'  {place}')
        if len(places) > 40:
            print(f'  … {len(places) - 40} more')
    if args.apply:
        print('\nNext: docs/rebrand-tunhub.md, stage A, "after the script".')
    return 0


if __name__ == '__main__':
    sys.exit(main())
