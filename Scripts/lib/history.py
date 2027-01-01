"""Shared HISTORY.md format, append, and staged-change checks."""

import argparse
from collections import Counter, defaultdict
from datetime import date, timedelta
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile


HISTORY = "HISTORY.md"
DATE = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}")
HEADING = re.compile(r" {0,3}(#{1,6})(?:[ \t]+(.*?)\s*|$)")
FENCE = re.compile(r" {0,3}(`{3,}|~{3,})(.*)")
PROTECTED_FILES = {
    "AGENTS.md", "CLAUDE.md", "DESIGN.md", "WRITING.md", "ENGINEERING.md", "MISCELLANEOUS.md",
    "Package.swift", "Package.resolved",
}
PROTECTED_DIRECTORIES = {
    "Sources", "Tests", "Scripts", "macOS", "packaging",
    "ChromeExtension", "Patches", ".githooks", ".github",
}


class HistoryError(Exception):
    pass


def git(*args, check=True):
    result = subprocess.run(["git", *args], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if check and result.returncode:
        raise HistoryError(result.stderr.decode(errors="replace").strip())
    return result


def today_in_japan():
    value = subprocess.check_output(
        ["date", "+%F"], env={**os.environ, "TZ": "Asia/Tokyo"}, text=True
    ).strip()
    if not DATE.fullmatch(value):
        raise HistoryError("日本時間の日付を取得できませんでした")
    return date.fromisoformat(value)


def markdown(lines):
    """Yield headings and substantive body text, ignoring formatting alone."""
    fence = None
    comment = False
    for index, line in enumerate(lines):
        if fence:
            match = FENCE.fullmatch(line)
            if match and match[1][0] == fence[0] and len(match[1]) >= len(fence) and not match[2].strip():
                fence = None
                continue
            heading = None
        else:
            visible = []
            while line:
                if comment:
                    end = line.find("-->")
                    if end < 0:
                        break
                    comment, line = False, line[end + 3:]
                else:
                    start = line.find("<!--")
                    if start < 0:
                        visible.append(line)
                        break
                    visible.append(line[:start])
                    comment, line = True, line[start + 4:]
            line = "".join(visible)
            match = FENCE.fullmatch(line)
            if match:
                fence = match[1]
                continue
            heading = HEADING.fullmatch(line) or re.fullmatch(r" {0,3}(#{1,2})([0-9].*)", line)
        if heading:
            yield index, (len(heading[1]), heading[2] or ""), None
        else:
            body = " ".join(line.split())
            if re.search(r"[^\W_]", body):
                yield index, None, body
    if fence or comment:
        raise HistoryError("閉じられていないコードブロックまたはコメントがあります")


def parse(text, today, *, baseline=False):
    """Return date positions, footer offset, and content grouped by date."""
    dates = {}
    footer = None
    day = None
    last = None
    section = False
    records = defaultdict(Counter)
    entries = defaultdict(Counter)
    lines = text.splitlines()
    for index, heading, body in markdown(lines):
        if heading:
            level, title = heading
            if level <= 2:
                section = False
                day = None
                if re.match(r"[0-9]", title):
                    try:
                        if level != 2 or not DATE.fullmatch(title) or (
                            not baseline and lines[index] != f"## {title}"
                        ):
                            raise ValueError
                        day = date.fromisoformat(title)
                    except ValueError:
                        raise HistoryError(f"{index + 1}行目: 実在する ## YYYY-MM-DD の日付が必要です")
                    if not baseline:
                        if day > today:
                            raise HistoryError(f"{index + 1}行目: {day} は未来の日付です (日本時間 {today})")
                        if day in dates:
                            raise HistoryError(f"{index + 1}行目: 日付 {day} が重複しています")
                        if last and day < last:
                            raise HistoryError(f"{index + 1}行目: 日付 {day} が昇順ではありません")
                        if footer is not None:
                            raise HistoryError(f"{index + 1}行目: 末尾の節の下に日付が置かれています")
                    dates[day] = index
                    last = day
                elif dates:
                    footer = index if footer is None else footer
            elif level == 3:
                section = bool(title.strip())
        elif day is not None and body:
            records[day][body] += 1
            if section:
                entries[day][body] += 1
    return dates, footer, records, entries


def update(path, title, body, today):
    title = title.strip()
    if not title or any(ord(character) < 32 for character in title):
        raise HistoryError("節名を空でない1行で指定してください")
    body = body.strip("\r\n")
    items = list(markdown(body.splitlines()))
    if not any(content for _, _, content in items):
        raise HistoryError("本文に空白や見出し以外の内容を入力してください")
    if any(heading and heading[0] <= 3 for _, heading, _ in items):
        raise HistoryError("本文内の見出しは #### 以下にしてください")

    lock = path.with_name(".history-update.lock")
    try:
        lock.mkdir()
    except FileExistsError:
        raise HistoryError("別の履歴更新が進行中です。終了後にやり直してください")
    try:
        if path.is_symlink() or not path.is_file():
            raise HistoryError("HISTORY.md が通常ファイルではありません")
        original = path.read_bytes()
        mode = stat.S_IMODE(path.stat().st_mode)
        text = original.decode()
        dates, footer, _, _ = parse(text, today)
        lines = text.splitlines(keepends=True)
        insertion = next((i for day, i in dates.items() if day > today), None)
        if insertion is None:
            insertion = footer if footer is not None else len(lines)
        while insertion > 0 and not lines[insertion - 1].strip():
            insertion -= 1
        before, after = "".join(lines[:insertion]), "".join(lines[insertion:])
        newline = "\r\n" if "\r\n" in text else "\n"
        entry = [f"### {title}", "", *body.splitlines()]
        if today not in dates:
            entry = [f"## {today}", "", *entry]
        separator = newline * (1 if before.endswith(newline) else 2) if before else ""
        gap = "" if not after or not after.splitlines()[0].strip() else newline
        updated = before + separator + newline.join(entry) + newline + gap + after
        parse(updated, today)
        with tempfile.NamedTemporaryFile(dir=path.parent, prefix=".history-", delete=False) as tmp:
            temporary = Path(tmp.name)
            try:
                tmp.write(updated.encode())
                tmp.flush()
                os.fchmod(tmp.fileno(), mode)
                os.fsync(tmp.fileno())
                if path.is_symlink() or path.read_bytes() != original:
                    raise HistoryError("HISTORY.md が並行編集されました。差分を確認してやり直してください")
                os.replace(temporary, path)
            finally:
                temporary.unlink(missing_ok=True)
    finally:
        lock.rmdir()
    print(f"{HISTORY}: {today} に「{title}」を追記しました")


def protected(path):
    directory, _, _ = path.partition("/")
    return (
        path in PROTECTED_FILES
        or directory in PROTECTED_DIRECTORIES
        or path.startswith("docs/") and path.endswith(".md")
    )


def verify(today, previous_day_reason, minor_docs_reason):
    changed = git("diff", "--cached", "--no-renames", "--name-only", "-z").stdout
    required = []
    for path in map(os.fsdecode, changed.split(b"\0")):
        if not protected(path):
            continue
        if path.endswith(".md"):
            difference = git(
                "diff", "--cached", "--ignore-all-space", "--ignore-blank-lines",
                "--exit-code", "--", f":(literal){path}", check=False,
            )
            if difference.returncode not in (0, 1):
                raise HistoryError(difference.stderr.decode(errors="replace").strip())
            if difference.returncode == 0:
                continue
        required.append(path)
    staged = git("show", f":{HISTORY}", check=False)
    if staged.returncode:
        raise HistoryError("HISTORY.md がステージにありません。ファイルを用意して git add HISTORY.md を実行してください")
    _, _, records, entries = parse(staged.stdout.decode(), today)

    if minor_docs_reason:
        if not required or any(not path.endswith(".md") for path in required):
            raise HistoryError("軽微な文書修正の例外は、対象の変更がMarkdown文書だけの場合に使えます")
        print(f"履歴記録の例外（軽微な文書修正）: {minor_docs_reason}")
        return
    if not required:
        return

    baseline = git("show", f"HEAD:{HISTORY}", check=False)
    before = baseline.stdout.decode() if not baseline.returncode else ""
    _, _, old_records, old_entries = parse(before, today, baseline=True)
    previous = today - timedelta(days=1)
    allowed = {today, previous} if previous_day_reason else {today}
    past = sorted(day for day in records if day not in allowed and records[day] - old_records[day])
    if past:
        dates = ", ".join(map(str, past))
        raise HistoryError(
            f"当日以外の日付に追記・書き換えがあります ({dates})。日本時間は {today} です。"
            "記録日を確認してください。正当な前日分は理由付きの例外、過去履歴の訂正のみなら別コミットを使用できます"
        )
    before_texts = set().union(*(values.keys() for values in old_records.values()))

    def has_entry(day):
        return any(line not in before_texts for line in entries[day] - old_entries[day])

    if not has_entry(today) and not (previous_day_reason and has_entry(previous)):
        raise HistoryError(
            f"{required[0]} の変更には日本時間 {today} の履歴本文の追記が必要です。"
            "Scripts/update-history.sh で追記し、git add HISTORY.md を実行してください"
        )
    if previous_day_reason and records[previous] - old_records[previous]:
        print(f"履歴記録の例外（{previous}）: {previous_day_reason}")


def main():
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="command", required=True)
    add = commands.add_parser("update")
    add.add_argument("title", help="履歴の節名（本文は標準入力）")
    check = commands.add_parser("verify")
    check.add_argument("--working-tree", action="store_true", help="作業ツリーの構造のみ検証")
    exceptions = check.add_mutually_exclusive_group()
    exceptions.add_argument("--allow-previous-day", metavar="理由")
    exceptions.add_argument("--minor-docs-reason", metavar="理由")
    args = parser.parse_args()
    try:
        root = git("rev-parse", "--show-toplevel").stdout.decode().rstrip("\n")
        os.chdir(root)
        today = today_in_japan()
        if args.command == "update":
            update(Path(HISTORY), args.title, sys.stdin.read(), today)
        elif args.working_tree:
            parse(Path(HISTORY).read_bytes().decode(), today)
        else:
            reasons = [
                args.allow_previous_day if args.allow_previous_day is not None
                else os.environ.get("MYIM_HISTORY_PREVIOUS_DAY_REASON"),
                args.minor_docs_reason if args.minor_docs_reason is not None
                else os.environ.get("MYIM_HISTORY_MINOR_DOCS_REASON"),
            ]
            if any(reason is not None and not reason.strip() for reason in reasons) or all(reasons):
                raise HistoryError("空でない例外理由を1種類だけ指定してください")
            verify(today, *reasons)
    except (HistoryError, ValueError, OSError, subprocess.CalledProcessError) as error:
        print(f"履歴検証: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
