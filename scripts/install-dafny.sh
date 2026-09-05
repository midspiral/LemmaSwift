#!/bin/sh

# Install the exact Dafny release LemmaSwift supports. The archive digest is part of this script so
# a changed or substituted download fails before any proof is trusted.

set -eu

version=4.11.0
destination=${1:-"${TMPDIR:-/tmp}/lemmaswift-dafny-$version"}

case "$(uname -s):$(uname -m)" in
  Darwin:arm64)
    asset="dafny-$version-arm64-macos-13.zip"
    checksum=c90c75e7d5db9c6ccbb7127840dfe43f0ac938b039a7ebed146d8ead383a572f
    ;;
  Darwin:x86_64)
    asset="dafny-$version-x64-macos-13.zip"
    checksum=5fc0de946c5b2fad33f16bd22a5b06f4fd0dfa7f6d770284237e3f1f3ca9f73d
    ;;
  Linux:x86_64)
    asset="dafny-$version-x64-ubuntu-22.04.zip"
    checksum=a46a9ff7cdd720f7955854c78e95df13f4cfe6b80691b05f8654fe19e8267179
    ;;
  *)
    printf '%s\n' "Dafny $version has no pinned archive for $(uname -s) $(uname -m)." >&2
    exit 1
    ;;
esac

archive="$destination/$asset"
archive_executable="$destination/dafny/dafny"
executable="$destination/bin/dafny"
url="https://github.com/dafny-lang/dafny/releases/download/v$version/$asset"
script_directory=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

digest() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

mkdir -p "$destination"
if [ ! -f "$archive" ] || [ "$(digest "$archive")" != "$checksum" ]; then
  printf '%s\n' "Downloading Dafny $version for $(uname -s) $(uname -m)..." >&2
  curl --fail --location --retry 3 --output "$archive.part" "$url"
  if [ "$(digest "$archive.part")" != "$checksum" ]; then
    printf '%s\n' "Checksum mismatch for $asset." >&2
    exit 1
  fi
  mv "$archive.part" "$archive"
fi

unzip -q -o "$archive" -d "$destination"
if [ ! -x "$archive_executable" ]; then
  printf '%s\n' "The Dafny archive did not contain an executable at $archive_executable." >&2
  exit 1
fi

installed=$("$archive_executable" --version | head -1 | tr -d '[:space:]')
case "$installed" in
  "$version"|"$version"+*) ;;
  *)
    printf '%s\n' "Expected Dafny $version; installed $installed." >&2
    exit 1
    ;;
esac

mkdir -p "$destination/bin"
cp "$script_directory/dafny-wrapper.sh" "$executable"
chmod +x "$executable"

printf '%s\n' "$executable"
