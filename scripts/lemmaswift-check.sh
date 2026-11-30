#!/bin/sh

# The gate that makes a stale proof impossible rather than merely detectable: regenerate from the
# current sources, prove the result, and fail if the committed proofs differed from what the
# sources imply. Runs after the toolchain is built, since it uses the built binary.

set -eu

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$repo_root"

lemmaswift=${LEMMASWIFT:-"$repo_root/tools/.build/debug/lemmaswift"}
if [ ! -x "$lemmaswift" ]; then
  printf '%s\n' "Missing $lemmaswift. Run scripts/swift-toolchain-build.sh first." >&2
  exit 1
fi

# Freshness first: it reads the committed artifacts and says whether they still match their
# sources. Running it before `check` means a drifted proof is reported as drift rather than
# silently corrected by the regeneration `check` performs. With no arguments,
# check the root workspace (`lemmaswift.toml`); pass explicit configs (such as
# `examples/lemmaswift.toml` once legacy text profiles are migrated) to check others.
if [ "$#" -eq 0 ]; then
  set -- "$repo_root/lemmaswift.toml"
fi
check_examples=0
for config in "$@"; do
  case "$config" in
    *examples/lemmaswift.toml) check_examples=1 ;;
  esac
  "$lemmaswift" freshness --config "$config"
  "$lemmaswift" check --config "$config"
done

# `check` regenerates, so anything it changed means the committed proofs were not what the
# sources imply. In CI that is a failure, not a fixup.
drift_paths="example/Proofs"
if [ "$check_examples" -eq 1 ]; then
  drift_paths="$drift_paths examples/Proofs"
fi
# shellcheck disable=SC2086
if ! git diff --quiet -- $drift_paths; then
  printf '%s\n' "Committed proofs differ from what the sources generate:" >&2
  # shellcheck disable=SC2086
  git --no-pager diff --stat -- $drift_paths >&2
  exit 1
fi
