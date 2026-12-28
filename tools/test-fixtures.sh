#!/usr/bin/env bash
set -euo pipefail

tools_dir="$(cd "$(dirname "$0")" && pwd)"
command -v jq >/dev/null || { echo "ERROR: fixtures require jq" >&2; exit 1; }

if [[ -n "${LEMMASWIFT:-}" ]]; then
  cli=("$LEMMASWIFT")
else
  cli=(swift run --package-path "$tools_dir" --quiet lemmaswift)
fi

run_cli() {
  "${cli[@]}" "$@"
}

fail() {
  echo "ERROR: $1" >&2
  exit 1
}

expect_failure() {
  local label="$1"
  local diagnostic="$2"
  shift 2
  if run_cli "$@" >"$fixture_dir/failure.json" 2>"$fixture_dir/failure.stderr"; then
    fail "$label unexpectedly succeeded"
  fi
  [[ ! -s "$fixture_dir/failure.json" ]] || fail "$label published partial JSON"
  grep -Fq -- "$diagnostic" "$fixture_dir/failure.stderr" || fail "$label lost its diagnostic"
}

fixture_dir="$(mktemp -d)"
trap 'rm -rf "$fixture_dir"' EXIT
mkdir "$fixture_dir/source files"
cp "$tools_dir/fixtures/bindings.swift" "$fixture_dir/source files/bindings.swift"

source_path="$fixture_dir/source files/bindings.swift"
report="$fixture_dir/bindings.json"
run_cli bindings "$source_path" --module FixtureBindings >"$report"

# Compare compiler identities to each other, never to hard-coded USR spellings.
# Positions refer to this fixture. UTF-8 prefix lengths give byte offsets even
# with the non-ASCII comment before the declarations.
jq -e --rawfile source "$source_path" '
  def declaration($line):
    [.declarations[] | select(.line == $line and .name == "choose(_:)")]
    | if length == 1 then .[0].usr else error("missing overload declaration") end;
  def call($line):
    [.references[] | select(.line == $line and .name == "choose(_:)")]
    | if length == 1 then .[0].targetUSR else error("missing overload call") end;
  def variable($snippet; $type):
    ($source | split($snippet)[0] | utf8bytelength) as $offset
    | any(.types[]; .kind == "variable" and .offset == $offset
        and .length == ($snippet | split(" ")[0] | utf8bytelength) and .type == $type);
  .module == "FixtureBindings"
  and (.source | endswith("/source files/bindings.swift"))
  and ([.declarations[] | select(.name == "choose(_:)")] | length == 2)
  and (declaration(3) != declaration(7))
  and (call(17) == declaration(3))
  and (call(23) == declaration(3))
  and (call(19) == declaration(7))
  and (call(28) == declaration(7))
  and ([.declarations[] | select(.name == "identity(_:)") | .usr] as $identity
    | ($identity | length == 1)
      and ([.references[] | select(.name == "identity(_:)")] | length == 3)
      and all(.references[] | select(.name == "identity(_:)"); .targetUSR == $identity[0]))
  and variable("inferredNumber ="; "Swift.Int")
  and variable("overloadedNumber ="; "Swift.Int")
  and variable("token = identity(\"outer\")"; "Swift.String")
  and variable("token = identity(seed)"; "Swift.Int")
  and variable("shadowedNumber ="; "Swift.Int")
  and any(.types[]; .kind == "expression" and .type == "Swift.String")
' "$report" >/dev/null || fail "compiler binding identities or inferred types are incorrect"

run_cli bindings "$source_path" --module FixtureBindings >"$fixture_dir/repeated.json"
cmp -s "$report" "$fixture_dir/repeated.json" || fail "binding report is nondeterministic"

run_cli bindings "$tools_dir/fixtures/empty.swift" >"$fixture_dir/empty.json"
jq -e '.module == "LemmaSwiftInput" and .declarations == [] and .references == []
  and .types == []' "$fixture_dir/empty.json" >/dev/null || fail "empty library produced facts"

expect_failure "invalid Swift" "error:" bindings "$tools_dir/fixtures/invalid.swift"
expect_failure "invalid unselected Swift" "cannot find 'missingOriginalName'" bindings "$tools_dir/fixtures/source-invalid-unselected.swift"
expect_failure "invalid syntax" "error:" bindings "$tools_dir/fixtures/invalid-syntax.swift"
expect_failure "missing file" "source file not found:" bindings "$fixture_dir/missing.swift"
expect_failure "directory input" "source file not found:" bindings "$fixture_dir"
expect_failure "missing source argument" "requires one Swift source path" bindings
expect_failure "empty module" "--module cannot be empty" bindings "$source_path" --module ""
expect_failure "missing module value" "optional --module" bindings "$source_path" --module
expect_failure "option as module" "requires a module name" bindings "$source_path" --module --help
expect_failure "extra source" "optional --module" bindings "$source_path" "$source_path"
expect_failure "unknown command" "unknown command" unsupported-command

run_cli --help | grep -Fq "Usage:" || fail "help is missing"
run_cli --version | grep -Fxq "lemmaswift 0.1.0" || fail "version is missing"
echo "Fixture bindings passed."
