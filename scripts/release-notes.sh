#!/bin/bash
# The notes of the next release: one file per change in release-notes/next, named after its issue (87.txt) or anything else,
# with lines like "NEW: Text.", "FIXED: Text." or "BREAKS: Text.". AGENTS.md says how to write them.
#
#   scripts/release-notes.sh check [base]         fails when shipped code changed since base (origin/main) and no note was added.
#                                                 A line "No-Release-Note: <reason>" at the end of a commit message skips it.
#   scripts/release-notes.sh compile <commit>     prints the notes that the commit has, as a page
#   scripts/release-notes.sh take <commit>        removes those from release-notes/next, and leaves what came later
set -euo pipefail
fail() { echo "release-notes: $*" >&2; exit 1; }
cd "$(dirname "$0")/.."
next=release-notes/next
line='^(NEW|FIXED|BREAKS): [^[:space:]]'
files() { git ls-tree --name-only "$1" "$next/" | grep '\.txt$' || true; }

compile() {
  local file name kind wrong all=""
  while read -r file; do
    [ -n "$file" ] || continue
    wrong="$(git show "$1:$file" | grep -vE "$line" | grep '[^[:space:]]' || true)"
    [ -z "$wrong" ] || fail "$file: not a line like \"NEW: Text.\": $wrong"
    name="$(basename "$file" .txt)"
    # The issue, for whoever wants more.
    if [[ "$name" =~ ^[0-9]+$ ]]; then name=" (#$name)"; else name=""; fi
    all+="$(git show "$1:$file" | grep -E "$line" | sed "s/[[:space:]]*\$/$name/" || true)"$'\n'
  done <<<"$(files "$1")"
  for kind in "BREAKS:What breaks" "NEW:New" "FIXED:Fixed"; do
    if grep -q "^${kind%%:*}: " <<<"$all"; then
      printf '## %s\n\n' "${kind#*:}"
      sed -n "s/^${kind%%:*}: /- /p" <<<"$all"
      echo
    fi
  done
}

case "${1:-}" in
  check)
    base="${2:-origin/main}"
    from="$(git merge-base "$base" HEAD)" || fail "no commit in common with $base"
    # Every note has to be readable, or a release finds out.
    compile HEAD >/dev/null
    changed="$(git diff --no-renames --name-only "$from" HEAD -- Sources schema frames models motions)"
    [ -n "$changed" ] || exit 0
    # Not as a git trailer: "Fixes #N" has no colon, and beside it git sees no trailers at all.
    if [ -n "$(git log --format=%h -i -E --grep='^No-Release-Note:[[:space:]]*[^[:space:]]' "$from..HEAD")" ]; then exit 0; fi
    if git diff --no-renames -U0 "$from" HEAD -- "$next" | grep -qE '^\+(NEW|FIXED|BREAKS): '; then exit 0; fi
    fail "what people get has changed, such as $(head -1 <<<"$changed"), and $next has no new note. Add one (AGENTS.md says how), or end the commit message with \"No-Release-Note: <reason>\" if nobody would notice." ;;
  compile) [ $# = 2 ] || fail "compile needs a commit"; compile "$2" ;;
  take)
    [ $# = 2 ] || fail "take needs a commit"
    while read -r file; do
      if [ -z "$file" ] || [ ! -f "$file" ]; then continue; fi
      left="$(grep -vxF -f <(git show "$2:$file") "$file" | grep '[^[:space:]]' || true)"
      if [ -n "$left" ]; then echo "$left" > "$file"; else rm "$file"; fi
    done <<<"$(files "$2")" ;;
  *) sed -n '2,9s/^# \{0,1\}//p' "$0" >&2; exit 64 ;;
esac
