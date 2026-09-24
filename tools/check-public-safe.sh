#!/usr/bin/env bash
# Pre-publication guard for this repository.
#
# Checks for PATTERNS, never for literal secret or personal values, so this
# script is itself safe to publish. Known-benign hits go in tools/allowlist.txt
# with a reason.
#
#   ./tools/check-public-safe.sh [repo_dir] [source_dir]
#
# Exit 0 = clean. Exit 1 = something needs looking at before you push.
# Exit 2 = the guard could not run, which is a failure, never a pass.
#
# PRIVATE TERMS: the names that must never ship (brands, vendors, research
# tools, competitor sites) are NOT in this file. A guard that lists them
# publishes them. They live in a git-ignored list, one per line:
#
#   tools/terms.local.txt            (default)
#   $PUBLIC_SAFE_TERMS               (any other path)
#
# The guard fails closed: it exits 2 if that list is missing or empty, if it
# is tracked by git, or if it sits inside the repo without being ignored. It
# also exits 2 if the source workspace is missing, because the copy check
# would then compare against nothing and report clean.
#
# NOTE ON grep: this script deliberately does NOT use grep. The `grep` on this
# machine is a shell function wrapping ugrep with --ignore-files, which honours
# .gitignore silently. A grep-based guard reports clean on exactly the files
# most worth catching, because those are the ones that get gitignored. The scan
# below is Python so there is no such surprise.

set -uo pipefail

cannot_run() {
  echo "check-public-safe: CANNOT RUN - $*" >&2
  echo "check-public-safe: this is a failure, not a clean result." >&2
  exit 2
}

ROOT="${1:-$(dirname "${BASH_SOURCE[0]}")/..}"
[ -d "$ROOT" ] || cannot_run "repo directory not found: $ROOT"
ROOT="$(cd "$ROOT" && pwd -P)"
SRC="${2:-$HOME/Documents/Code/Project3229}"
[ -d "$SRC" ] || cannot_run "source workspace not found: $SRC
  The byte-identical and verbatim checks need it. Pass it as the second argument."

TERMS_FILE="${PUBLIC_SAFE_TERMS:-$ROOT/tools/terms.local.txt}"
[ -f "$TERMS_FILE" ] && [ -r "$TERMS_FILE" ] || cannot_run "private term list not found or not readable: $TERMS_FILE
  Restore it from your private copy, or point PUBLIC_SAFE_TERMS at it.
  Without it the guard would scan for none of the names that must not ship."
TERMS_FILE="$(cd "$(dirname "$TERMS_FILE")" && pwd -P)/$(basename "$TERMS_FILE")"

if git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  if git -C "$ROOT" ls-files --error-unmatch -- "$TERMS_FILE" >/dev/null 2>&1; then
    cannot_run "the private term list is tracked by git: $TERMS_FILE
  Untrack it (git rm --cached) before anything is pushed; it names what must not ship."
  fi
  case "$TERMS_FILE" in
    "$ROOT"/*)
      git -C "$ROOT" check-ignore -q -- "$TERMS_FILE" || cannot_run "the private term list is inside the repo but not git-ignored: $TERMS_FILE
  Add it to .gitignore; one 'git add' would publish it." ;;
  esac
fi

python3 - "$ROOT" "$SRC" "$ROOT/tools/allowlist.txt" "$TERMS_FILE" <<'PY'
import hashlib, math, os, re, sys

root, src, allow_path, terms_path = sys.argv[1:5]

# --- private terms, loaded from outside the tracked tree -------------------
TERMS = []
for line in open(terms_path, encoding="utf-8"):
    entry = line.split("#")[0].strip().lower()
    if entry and entry not in TERMS:
        TERMS.append(entry)
if not TERMS:
    print(f"check-public-safe: CANNOT RUN - private term list is empty: {terms_path}\n"
          "check-public-safe: this is a failure, not a clean result.", file=sys.stderr)
    sys.exit(2)

allow = set()
if os.path.exists(allow_path):
    for line in open(allow_path, encoding="utf-8"):
        line = line.split("#")[0].strip()
        if line:
            allow.add(line.lower())

SKIP_DIRS = {".git", "node_modules", "__pycache__", ".venv"}
# The scanner defines the very patterns it looks for, so it matches itself on
# every run. These two files are exempt from the pattern rules and reviewed by
# hand, but they are still scanned for the private terms: the guard and its
# allowlist are exactly where a term would slip back in.
SELF_FILES = {os.path.join("tools", "check-public-safe.sh"),
              os.path.join("tools", "allowlist.txt")}
# The private list itself is never scanned: it is all hits by definition. It
# can only be inside the repo if it is git-ignored, which is checked above.
terms_rel = os.path.relpath(terms_path, root)
SKIP_FILES = set() if terms_rel.startswith(os.pardir) else {terms_rel}
BANNED_EXT = {".png", ".jpg", ".jpeg", ".tif", ".tiff", ".svg", ".psd", ".ai"}

# --- 1. credential names, prefixes and key blocks -------------------------
# Vendor-specific names and prefixes go in the private list, not here.
CREDENTIAL = [
    re.compile(r"\b[A-Z][A-Z0-9]*_(?:API_)?(?:TOKEN|KEY|SECRET)\b"),
    re.compile(r"\bsk-[A-Za-z0-9]{12,}"),
    re.compile(r"\bghp_[A-Za-z0-9]{20,}"),
    re.compile(r"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"),
    re.compile(r"-----BEGIN (?:RSA |EC |OPENSSH |)PRIVATE KEY-----"),
]

# --- 2. private terms: loaded above from the git-ignored list -------------
# Brands, vendors, research tools and third-party sites. Matched as
# case-insensitive substrings, so a domain is caught in prose or in a URL.

# --- 3. personal identifiers, by shape rather than by value ---------------
EMAIL = re.compile(r"\b[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}\b")
PHONE = re.compile(r"(?<!\d)(?:\+?1[ .\-])?\(?\d{3}\)?[ .\-]\d{3}[ .\-]\d{4}(?!\d)")
STREET = re.compile(r"\b\d{1,5}[A-Za-z]?[ \-]\d{0,5}\s?\w*\s+"
                    r"(?:Street|St|Avenue|Ave|Road|Rd|Drive|Dr|Lane|Ln|Way|Blvd|Boulevard|Court|Ct|Place|Pl)\b",
                    re.I)
EMAIL_OK = ("example.com", "example.org", "noreply.github.com")

# --- 4. paths that should never be referenced -----------------------------
PATHS = [re.compile(r"(?<![\w.])\.env(?:\.[\w]+)?\b"),
         re.compile(r"\.pem\b"), re.compile(r"\.key\b")]

# --- 5. high-entropy strings ----------------------------------------------
TOKEN = re.compile(r"[A-Za-z0-9+/=_\-]{20,}")

def entropy(s):
    if not s:
        return 0.0
    return -sum((n / len(s)) * math.log2(n / len(s))
                for n in (s.count(c) for c in set(s)))

findings, warnings = [], []

def add(kind, rel, lineno, hit, line):
    if hit.lower() in allow:
        return
    findings.append((kind, rel, lineno, hit, line.strip()[:110]))

# --- collect source text for the near-identical check ---------------------
src_hashes, src_lines = set(), set()
for dirpath, dirnames, filenames in os.walk(src):
    dirnames[:] = [d for d in dirnames if d not in SKIP_DIRS]
    for fn in filenames:
        p = os.path.join(dirpath, fn)
        try:
            raw = open(p, "rb").read()
        except OSError:
            continue
        src_hashes.add(hashlib.sha256(raw).hexdigest())
        try:
            for ln in raw.decode("utf-8", "ignore").splitlines():
                ln = " ".join(ln.split())
                if len(ln.split()) >= 12:
                    src_lines.add(ln)
        except Exception:
            pass

# --- scan the repo ---------------------------------------------------------
for dirpath, dirnames, filenames in os.walk(root):
    dirnames[:] = [d for d in dirnames if d not in SKIP_DIRS]
    for fn in filenames:
        path = os.path.join(dirpath, fn)
        rel = os.path.relpath(path, root)
        if rel in SKIP_FILES:
            continue
        if rel in SELF_FILES:
            # Terms only, and the allowlist cannot excuse them: allowlisting a
            # private term would publish it in the allowlist.
            try:
                own = open(path, "rb").read().decode("utf-8", "ignore")
            except OSError:
                continue
            for lineno, line in enumerate(own.splitlines(), 1):
                for t in TERMS:
                    if t in line.lower():
                        findings.append(("TERM", rel, lineno, t, line.strip()[:110]))
            continue
        ext = os.path.splitext(fn)[1].lower()

        if ext in BANNED_EXT:
            findings.append(("ASSET", rel, 0, ext, "generated assets must not ship"))
            continue

        try:
            raw = open(path, "rb").read()
        except OSError:
            continue

        if hashlib.sha256(raw).hexdigest() in src_hashes:
            findings.append(("COPIED", rel, 0, "byte-identical",
                             "identical to a file in the source workspace: rewrite it"))

        text = raw.decode("utf-8", "ignore")
        for lineno, line in enumerate(text.splitlines(), 1):
            low = line.lower()

            for rx in CREDENTIAL:
                for m in rx.finditer(line):
                    add("CREDENTIAL", rel, lineno, m.group(0), line)

            for t in TERMS:
                if t in low:
                    add("TERM", rel, lineno, t, line)

            for m in EMAIL.finditer(line):
                if not m.group(0).lower().endswith(EMAIL_OK):
                    add("EMAIL", rel, lineno, m.group(0), line)
            for m in PHONE.finditer(line):
                add("PHONE", rel, lineno, m.group(0), line)
            for m in STREET.finditer(line):
                add("ADDRESS", rel, lineno, m.group(0), line)

            # The PATH rule catches documents that reference a secret file.
            # .gitignore exists to name those patterns, so it is exempt from
            # this rule only. Every other rule still applies to it.
            if os.path.basename(rel) != ".gitignore":
                for rx in PATHS:
                    for m in rx.finditer(line):
                        add("PATH", rel, lineno, m.group(0), line)

            for m in TOKEN.finditer(line):
                tok = m.group(0)
                if ("/" in tok or "\\" in tok or tok.count("_") > 2
                        or len(tok) < 24 or entropy(tok) <= 4.2):
                    continue
                if tok.lower() not in allow:
                    add("ENTROPY", rel, lineno, tok[:12] + "...", line)

            norm = " ".join(line.split())
            if len(norm.split()) >= 12 and norm in src_lines:
                warnings.append(("VERBATIM", rel, lineno, "",
                                 "line appears word-for-word in a source file"))

# --- report ---------------------------------------------------------------
if warnings:
    print(f"\n{len(warnings)} warning(s) - not blocking, but look:\n")
    for kind, rel, lineno, _, note in warnings:
        print(f"  [{kind}] {rel}:{lineno}  {note}")

if findings:
    print(f"\n{len(findings)} finding(s) - resolve before publishing:\n")
    for kind, rel, lineno, hit, ctx in findings:
        print(f"  [{kind}] {rel}:{lineno}")
        print(f"      {hit}")
        print(f"      {ctx}")
    print("\nIf a hit is genuinely benign, add the exact value to "
          "tools/allowlist.txt with a reason. A TERM hit cannot be allowlisted:\n"
          "the allowlist is published, so remove the term from the text instead.")
    sys.exit(1)

print(f"  safety check: clean ({len(TERMS)} private terms checked)")
sys.exit(0)
PY
