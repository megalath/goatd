#!/usr/bin/python3 -I
"""Refuses commits and pushes that contain what someone put into their own Goatd.

Git runs it through the hooks that scripts/install_hooks.sh installs. It exists
because this repo is public and its developers use Goatd daily: their saved text,
settings and captures are on the same Mac as the code, and one careless `git add`
or pasted value would publish them.

It reads the installed app's data each time and compares in memory. A stored list
or hash of the private text would itself be something that can leak, so nothing is
kept, and a refusal names the hotkey by number and never shows its text. For the
same reason a crash prints only the error's type.

Pushes are checked as well as commits, because a rebase, a cherry-pick or
`git commit --no-verify` creates commits without running the commit check.
"""
import glob
import hashlib
import json
import os
import re
import subprocess
import sys
import urllib.parse
from base64 import b64encode

APP_DATA = os.environ.get("GOATD_DATA_DIR") or os.path.expanduser("~/Library/Application Support/Goatd")
ZERO = re.compile(r"^0+$")
# Names Goatd gives to its own files. Also in .gitignore, which `git add -f` skips.
APP_FILE = re.compile(
    r"(^|/)(Goatd (Screenshot|Recording|Screen|Camera) [^/]*|preferences[^/]*\.json|com\.megalath\.goatd[^/]*\.plist"
    r"|[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}/[^/]*)$", re.I)
MEDIA = re.compile(r"\.(png|jpe?g|heic|tiff?|gif|webp|pdf|mp4|mov|m4v|m4a|wav)$", re.I)
MEDIA_FOLDERS = ("docs/images/", "Resources/")
SETTINGS = re.compile(rb'"(customHotkeys|knownHotkeys)"\s*:')


def git(*args, data=None):
    return subprocess.run(["git", *args], input=data, stdout=subprocess.PIPE, check=True).stdout


def blob(sha):
    return b"" if ZERO.match(sha) else git("cat-file", "blob", sha)


class SavedText:
    """One saved hotkey, in every form it could take in a file."""

    def __init__(self, number, value):
        self.number = number
        # One line of a longer text is as private as the whole.
        texts = {value} | {line.strip() for line in value.splitlines() if len(line.strip()) >= 8}
        forms = set()
        for text in texts:
            forms |= {text, json.dumps(text)[1:-1], json.dumps(text, ensure_ascii=False)[1:-1],
                      urllib.parse.quote(text), urllib.parse.quote_plus(text)}
        patterns = []
        for form in forms:
            for encoding in ("utf-8", "utf-16-le"):
                pattern = re.escape(form.lower().encode(encoding))
                # Short text sits inside ordinary words, so it only counts on its own.
                if len(value) < 6:
                    pattern = rb"(?<![a-z0-9])" + pattern + rb"(?![a-z0-9])"
                patterns.append(pattern)
        self.plain = re.compile(b"|".join(patterns))
        encoded = [re.escape(b64encode(t.encode()).rstrip(b"=")[:-1]) for t in texts if len(t) >= 8]
        self.encoded = re.compile(b"|".join(encoded)) if encoded else None

    def count(self, data):
        found = len(self.plain.findall(data.lower()))
        return found + (len(self.encoded.findall(data)) if self.encoded else 0)


class Guard:
    def __init__(self):
        self.problems = []
        self.saved = []
        folders = [os.path.join(APP_DATA, "History")]
        # Includes the copy Goatd sets aside when it cannot read its settings.
        for path in glob.glob(os.path.join(glob.escape(APP_DATA), "preferences*.json")):
            with open(path, "rb") as file:
                raw = file.read()
            try:
                settings = json.loads(raw)
            except ValueError:
                sys.exit("Refused: Goatd's settings file could not be read, so saved text cannot be checked.")
            for hotkey in settings.get("customHotkeys", []):
                if hotkey["value"].strip():
                    self.saved.append(SavedText(len(self.saved) + 1, hotkey["value"].strip()))
            folders += [settings.get(key) for key in ("screenshotsFolderPath", "recordingsFolderPath")]
        # Sizes only: reading every capture for each commit would be slow.
        self.captures = {}
        for folder in filter(None, folders):
            for parent, _, names in os.walk(folder):
                # A save folder set to a parent of this repo also holds code.
                if folder != folders[0]:
                    names = [n for n in names if MEDIA.search(n)]
                for name in names:
                    path = os.path.join(parent, name)
                    if os.path.isfile(path):
                        self.captures.setdefault(os.path.getsize(path), []).append(path)

    def refuse(self, where, why):
        # The place can hold the private text too, as a file name.
        if any(text.count(where.encode()) for text in self.saved):
            where = "a file whose name contains saved text"
        problem = f"{where}: {why}"
        if problem not in self.problems:
            self.problems.append(problem)

    def text(self, where, new, old=b""):
        # Only new uses count. Otherwise a hotkey for a website the README already
        # links to would block every later change to the README.
        for text in self.saved:
            if text.count(new) > text.count(old):
                self.refuse(where, f"contains the text of your saved hotkey number {text.number}")

    def is_capture(self, data):
        paths = self.captures.get(len(data), []) if data else []
        if not paths:
            return False
        wanted = hashlib.sha256(data).digest()
        for path in paths:
            with open(path, "rb") as file:
                if hashlib.sha256(file.read()).digest() == wanted:
                    return True
        return False

    def changes(self, raw):
        """Checks the files in the output of `git diff --raw -z --no-renames`."""
        fields = raw.decode("utf-8", "surrogateescape").split("\0")
        for info, path in zip(fields[::2], fields[1::2]):
            _, mode, old, new, status = info.lstrip(":").split()
            if status == "D" or mode == "160000":
                continue
            data, before = blob(new), blob(old)
            self.text(path, data, before)
            self.text(path, os.fsencode(path), os.fsencode(path) if status != "A" else b"")
            if APP_FILE.search(path):
                self.refuse(path, "is a file Goatd makes from what you put into it")
            elif self.is_capture(data):
                self.refuse(path, "is one of your captures")
            elif MEDIA.search(path) and not path.startswith(MEDIA_FOLDERS):
                self.refuse(path, "is a picture or recording outside docs/images and Resources")
            # Code and docs may name these settings. A file that starts as JSON is a copy.
            if data.lstrip().startswith(b"{") and SETTINGS.search(data):
                self.refuse(path, "is a copy of Goatd's settings")

    def commit(self, sha):
        parents = git("rev-list", "--parents", "-n", "1", sha).decode().split()[1:]
        # A merge is compared with its first parent, so what it brings in is checked too.
        base = [parents[0], sha] if parents else ["--root", "--no-commit-id", sha]
        self.changes(git("diff-tree", "-r", "--raw", "-z", "--no-abbrev", "--no-renames", *base))
        self.text(f"the message of commit {sha[:9]}", git("log", "-1", "--format=%an%n%ae%n%B", sha))

    def finish(self):
        if self.problems:
            print("Refused: this would publish private data from your Goatd.", file=sys.stderr)
            for problem in self.problems:
                print(f"  - {problem}", file=sys.stderr)
            print("Take it out and use made-up content instead. See CLAUDE.md, Private app data.", file=sys.stderr)
            sys.exit(1)


def main():
    hook, args = sys.argv[1], sys.argv[2:]
    guard = Guard()
    if hook == "pre-commit":
        has_head = subprocess.run(["git", "rev-parse", "-q", "--verify", "HEAD"], stdout=subprocess.DEVNULL).returncode == 0
        base = "HEAD" if has_head else git("hash-object", "-t", "tree", "--stdin", data=b"").decode().strip()
        guard.changes(git("diff", "--cached", "--raw", "-z", "--no-abbrev", "--no-renames", base))
    elif hook == "commit-msg":
        with open(args[0], "rb") as file:
            guard.text("the commit message", file.read())
    elif hook == "pre-push":
        for line in sys.stdin:
            _, sha, remote_ref, _ = line.split()
            if ZERO.match(sha):
                continue
            guard.text("the branch or tag name", remote_ref.encode())
            if git("cat-file", "-t", sha).strip() == b"tag":
                guard.text("the tag message", git("cat-file", "tag", sha))
            for commit in git("rev-list", sha, "--not", f"--remotes={args[0]}").decode().split():
                guard.commit(commit)
    else:
        sys.exit(f"Unknown hook: {hook}")
    guard.finish()


def report(kind, _, trace):
    while trace.tb_next:
        trace = trace.tb_next
    print(f"Refused: the private data check failed ({kind.__name__}, line {trace.tb_lineno}).", file=sys.stderr)


if __name__ == "__main__":
    sys.excepthook = report
    main()
