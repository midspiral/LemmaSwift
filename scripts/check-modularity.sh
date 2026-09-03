#!/usr/bin/env bash
# Structural budget check for the LemmaSwift toolchain.
# Files must stay under MAX_FILE lines, functions under MAX_FUNC lines.
# Function extent is measured by indentation: a func ends at the closing brace
# sitting at the same indent column as its declaration (the codebase is swift-format'd).
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/toolchain"
MAX_FILE=${MAX_FILE:-200}
MAX_FUNC=${MAX_FUNC:-20}
status=0

echo "== files over ${MAX_FILE} lines =="
big=0
while read -r count path; do
  [ "$path" = "total" ] && continue
  if [ "$count" -gt "$MAX_FILE" ]; then printf '  %4d  %s\n' "$count" "$path"; big=1; fi
done < <(cd "$ROOT" && wc -l $(find Sources Tests -name '*.swift' -not -path '*/Generated/*') | sort -rn)
[ "$big" -eq 0 ] && echo "  none" || status=1

echo "== functions over ${MAX_FUNC} lines =="
for file in $(cd "$ROOT" && find Sources Tests -name '*.swift' -not -path '*/Generated/*'); do
  awk -v max="$MAX_FUNC" -v f="$file" '
    match($0, /^[[:space:]]*/) { indent = RLENGTH }
    /func / && !open && $0 ~ /^[[:space:]]*(public |package |internal |private |fileprivate |static |mutating |override |final |nonisolated )*func / {
      open = 1; start = NR; col = indent; name = $0; gsub(/^[[:space:]]+/, "", name); next
    }
    open && $0 ~ /^[[:space:]]*}/ && indent == col {
      len = NR - start + 1
      if (len > max) printf "  %4d  %s:%d  %s\n", len, f, start, substr(name, 1, 78)
      open = 0
    }
  ' "$ROOT/$file"
done | sort -rn > /tmp/lemma-func-check.txt
if [ -s /tmp/lemma-func-check.txt ]; then cat /tmp/lemma-func-check.txt; status=1; else echo "  none"; fi

echo "== totals =="
(cd "$ROOT" && echo "  files: $(find Sources Tests -name '*.swift' -not -path '*/Generated/*' | wc -l | tr -d ' ')  lines: $(wc -l $(find Sources Tests -name '*.swift' -not -path '*/Generated/*') | tail -1 | awk '{print $1}')  functions over ${MAX_FUNC}: $(wc -l < /tmp/lemma-func-check.txt | tr -d ' ')")
exit $status
