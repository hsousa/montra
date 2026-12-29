#!/bin/bash
# Makes a release of what is on main: scripts/release.sh [--next <version>] [--confirm]
# Shows the plan and the notes, made from release-notes/next. With --confirm it tests, builds, signs, notarizes, publishes on GitHub and in the
# Homebrew tap, and raises Tool.version to the next one (the next minor one if not given). If it stops, run it again: what is published stays, and the rest follows.
#
# Needs a Developer ID Application certificate in the keychain (MONTRA_SIGN_IDENTITY picks one of several), Apple's notary
# login saved in the login keychain as `montra` (another name goes in MONTRA_NOTARY_PROFILE), gh, and what scripts/smoke.sh needs.
# The Mac may be locked meanwhile, but not logged out.
set -euo pipefail
usage() { echo "usage: scripts/release.sh [--next <version>] [--confirm]" >&2; exit 64; }
fail() { echo "release: $*" >&2; exit 1; }
confirm="" next=""
while [ $# -gt 0 ]; do
  case "$1" in
    --confirm) confirm=1 ;;
    --next) [ $# -gt 1 ] || usage; next="$2"; shift ;;
    *) usage ;;
  esac
  shift
done
cd "$(dirname "$0")/.."
source=Sources/MontraCore/Config.swift
profile="${MONTRA_NOTARY_PROFILE:-montra}"
# Named, because where notarytool saves a login otherwise can't be read while the screen is locked.
keychain="$HOME/Library/Keychains/login.keychain-db"
login=(--keychain-profile "$profile" --keychain "$keychain")
repo=hsousa/montra tap=hsousa/homebrew-tap

git fetch -q --tags origin main
head="$(git rev-parse HEAD)"
version="$(sed -n 's/.*public static let version = "\([0-9.]*\)".*/\1/p' "$source")"
number='^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
[[ "$version" =~ $number ]] || fail "can't read the version in $source"
major="${BASH_REMATCH[1]}" minor="${BASH_REMATCH[2]}" patch="${BASH_REMATCH[3]}"
next="${next:-$major.$((minor + 1)).0}"
[[ "$next" =~ $number ]] || fail "$next is not a version like 0.13.0"
if [ "$next" = "$version" ] || [ "$(printf '%s\n' "$version" "$next" | sort -V | tail -1)" != "$next" ]; then fail "$next doesn't come after $version"; fi

work=".montra/dev/release"
name="montra-$version-macos-arm64" notes="$work/notes-$version.md"
mkdir -p "$work"

# Everything that is wrong at once, before anything is made.
problems=()
problem() { problems+=("$1"); }
[ -z "$(git status --porcelain)" ] || problem "there are changes that aren't committed"
[ "$head" = "$(git rev-parse origin/main)" ] || problem "this isn't what origin/main is: git switch main && git pull"
# Both go with the archive: the README has the credits that the models' licence asks for.
for file in LICENSE README.md; do [ -f "$file" ] || problem "there is no $file"; done
for tool in gh jq xcodegen; do command -v "$tool" >/dev/null || problem "needs $tool: brew install $tool"; done

published="" signed_in=""
if command -v gh >/dev/null; then
  if gh auth status >/dev/null 2>&1; then signed_in=1; else problem "gh isn't signed in: gh auth login"; fi
fi
if [ -n "$signed_in" ]; then
  # A release that can't be read must not pass for one that isn't there. Drafts are listed too, but aren't public yet.
  if releases="$(gh release list --limit 1000 --json tagName,isDraft --jq '.[] | "\(.tagName) \(.isDraft)"')"; then
    if grep -qxF "$version false" <<<"$releases"; then published=1; fi
    if grep -qxF "$version true" <<<"$releases"; then problem "GitHub has a draft of $version: look at it, then gh release delete $version"; fi
  else
    problem "can't read the releases on GitHub"
  fi
  # Homebrew downloads as anyone would.
  for each in "$repo" "$tap"; do
    if ! visibility="$(gh repo view "$each" --json visibility --jq .visibility 2>/dev/null)"; then problem "can't see $each on GitHub"
    elif [ "$visibility" != PUBLIC ]; then problem "$each isn't public, so Homebrew can't install from it"; fi
  done
fi

if [ -z "$published" ]; then
  if git rev-parse -q --verify "refs/tags/$version" >/dev/null; then problem "the tag $version exists without a release: find out why, then delete it here and on GitHub"; fi

  identity="${MONTRA_SIGN_IDENTITY:-}"
  if [ -z "$identity" ]; then
    identities="$(security find-identity -v -p codesigning | awk '/"Developer ID Application:/ { print $2 }' | sort -u)"
    case "$(grep -c . <<<"$identities" || true)" in
      0) problem "no Developer ID Application certificate in the keychain: Xcode > Settings > Accounts > Manage Certificates" ;;
      1) identity="$identities" ;;
      *) problem "several Developer ID Application certificates: put the hash of one in MONTRA_SIGN_IDENTITY (security find-identity -v -p codesigning)" ;;
    esac
  fi
  xcrun notarytool history "${login[@]}" >/dev/null 2>&1 ||
    problem "Apple's notary doesn't answer to the login \"$profile\": xcrun notarytool store-credentials $profile --keychain $keychain"

  before="$(git describe --tags --abbrev=0 2>/dev/null || true)"
  if ! scripts/release-notes.sh compile "$head" > "$notes"; then
    problem "a note in release-notes/next can't be read"
  elif [ ! -s "$notes" ]; then
    problem "there is nothing to release: release-notes/next has no notes"
  elif grep -qxF "## What breaks" "$notes" && [ "$patch" != 0 ]; then
    problem "$version may not break anything, only a version that ends in .0: raise it in $source"
  fi
fi

if [ -n "$published" ]; then
  echo "montra $version is published on GitHub. Left to do: Homebrew, if it doesn't have it yet, and raising the version to $next."
else
  echo "montra $version, from $(git log -1 --format='%h %s')"
  echo "  before    ${before:-no release}"
  echo "  archive   $name.zip, Apple silicon only"
  echo "  Homebrew  brew install ${tap/homebrew-/}/montra"
  echo "  then      raises the version to $next"
  echo "  notes     from release-notes/next:"
  echo
  sed 's/^\(.\)/    \1/' "$notes"
fi
if [ ${#problems[@]} -gt 0 ]; then
  echo "In the way:"
  printf '  - %s\n' "${problems[@]}"
  exit 1
fi
if [ -z "$confirm" ]; then echo "Nothing is published yet: add --confirm."; exit 0; fi

if [ -z "$published" ]; then
  swift test
  swift build -c release --product montra
  folder="$work/$name"
  rm -rf "$folder" "$folder.zip"
  mkdir -p "$folder/bin" "$folder/share/montra"
  cp .build/release/montra "$folder/bin/montra"
  # As scripts/install.sh lays it out, without the `build` file, so that --version is plain.
  cp -R frames models "$folder/share/montra/"
  if [ -d motions ]; then cp -R motions "$folder/share/montra/"; fi
  cp LICENSE README.md "$folder/"
  # The names of local symbols hold the folder it was built in.
  strip -x "$folder/bin/montra"
  codesign --force --options runtime --timestamp --sign "$identity" "$folder/bin/montra"
  codesign --verify --strict "$folder/bin/montra"
  says="$("$folder/bin/montra" --version)"
  [ "$says" = "$version" ] || fail "the build calls itself $says, not $version"
  # The very file that people get.
  scripts/smoke.sh "$folder/bin/montra"

  ditto -c -k --norsrc --keepParent "$folder" "$folder.zip"
  # notarytool can end well when Apple said no.
  answer="$(xcrun notarytool submit "$folder.zip" "${login[@]}" --wait --output-format json)" || fail "sending it to Apple's notary failed: $answer"
  if [ "$(jq -r .status <<<"$answer")" != Accepted ]; then
    xcrun notarytool log "$(jq -r .id <<<"$answer")" "${login[@]}" >&2 || true
    fail "Apple didn't notarize it: $answer"
  fi
  # A command can't carry the ticket with it, so Macs ask Apple. So does this. The answer can come some seconds after the notary's.
  for try in {1..30}; do
    if codesign --verify --strict -R=notarized --check-notarization "$folder/bin/montra"; then break; fi
    [ "$try" -lt 30 ] || fail "Apple notarized it, but Macs still don't see it after five minutes. Nothing is published: run this again later"
    sleep 10
  done

  # Makes the tag as well, on the commit that was tested, even if main has moved on.
  gh release create "$version" "$folder.zip" --target "$head" --title "montra $version" --notes-file "$notes"
fi

# Before the version is raised: after that, a run is about the next release.
formula() {
  cat <<END
# Written by scripts/release.sh in https://github.com/$repo: change it there.
class Montra < Formula
  desc "Turns an app into store screenshots"
  homepage "https://github.com/$repo"
  url "https://github.com/$repo/releases/download/$version/$name.zip"
  sha256 "$1"
  # MIT, but not the device frames and the 3D models: see the README.
  license :cannot_represent

  depends_on arch: :arm64
  depends_on macos: :tahoe

  def install
    # montra finds its frames and models next to bin.
    prefix.install "bin", "share"
  end

  test do
    assert_equal version.to_s, shell_output("#{bin}/montra --version").strip
  end
end
END
}
tap_failed() { fail "montra $version is published on GitHub, but not in $tap: $1. Fix that and run this again"; }
rm -rf "$work/download" "$work/tap"
mkdir -p "$work/download"
# What GitHub gives people, also when an earlier run published it.
gh release download "$version" --pattern "$name.zip" --dir "$work/download" || tap_failed "can't download $name.zip"
gh repo clone "$tap" "$work/tap" || tap_failed "can't clone it"
mkdir -p "$work/tap/Formula"
formula "$(shasum -a 256 "$work/download/$name.zip" | cut -d ' ' -f 1)" > "$work/tap/Formula/montra.rb"
git -C "$work/tap" add Formula/montra.rb
if ! git -C "$work/tap" diff --cached --quiet; then
  git -C "$work/tap" commit -qm "montra $version" || tap_failed "can't commit"
  git -C "$work/tap" push -q origin HEAD:main || tap_failed "can't push"
fi

# Others may have landed meanwhile.
git fetch -q --tags origin main
git rebase -q origin/main
# The notes that were published, which are those of the commit with the tag. Later ones wait for the next release.
scripts/release-notes.sh compile "$version^{commit}" > "release-notes/$version.md"
scripts/release-notes.sh take "$version^{commit}"
sed -i '' "s/\(public static let version = \)\"$version\"/\1\"$next\"/" "$source"
git diff --quiet -- "$source" && fail "montra $version is published, but $source has no $version to raise any more: look at it"
git add release-notes "$source"
git commit -qm "Raise the version to $next"
git push -q origin HEAD:main || fail "montra $version is published, but main can't be pushed. The version is raised in a commit here: git pull --rebase origin main && git push origin HEAD:main"
echo "montra $version is published, and main is $next. Install it here with scripts/install.sh."
