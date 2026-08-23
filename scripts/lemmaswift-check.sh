#!/bin/sh

# The gate that makes a stale proof impossible rather than merely detectable: regenerate from the
# current sources, prove the result, and fail if the committed proofs differed from what the
# sources imply. Runs after the toolchain is built, since it uses the built binary.

set -eu

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$repo_root"

lemmaswift="$repo_root/toolchain/.build/debug/lemmaswift"
if [ ! -x "$lemmaswift" ]; then
  printf '%s\n' "Missing $lemmaswift. Run scripts/swift-toolchain-build.sh first." >&2
  exit 1
fi

# Freshness first: it reads the committed artifacts and says whether they still match their
# sources. Running it before `check` means a drifted proof is reported as drift rather than
# silently corrected by the regeneration `check` performs. The focused examples are their own
# workspace, separate from the Wordle app, so each configuration is checked explicitly.
for config in "$repo_root/lemmaswift.toml" "$repo_root/examples/lemmaswift.toml"; do
  "$lemmaswift" freshness --config "$config"
  "$lemmaswift" check --config "$config"
done

# `check` regenerates, so anything it changed means the committed proofs were not what the
# sources imply. In CI that is a failure, not a fixup.
if ! git diff --quiet -- example/Proofs examples/Proofs; then
  printf '%s\n' "Committed proofs differ from what the sources generate:" >&2
  git --no-pager diff --stat -- example/Proofs examples/Proofs >&2
  exit 1
fi
