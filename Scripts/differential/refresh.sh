#!/usr/bin/env bash
# Rewrites the ruby and rust columns of a differential manifest (design §10.3) by running both
# reference tools on every row, one instance per process.
#
# Usage: Scripts/differential/refresh.sh [MANIFEST.tsv ...]
#   Default: Tests/CDDLTests/Differential/manifest.tsv. `schemas/...` and `instances/...` cells are
#   relative to the manifest's folder.
# Environment: RUBY_CDDL (the gem's bin/cddl, run with `ruby`) and RUST_CDDL (the cddl binary),
#   plus whatever GEM_HOME and GEM_PATH the gem needs.
#
# Exit status: 2 when a tool is not the pinned version, 1 when a row without a note no longer
# agrees with its expected verdict (the columns are rewritten anyway), 0 otherwise.
set -euo pipefail

readonly RUBY_PIN=4.1.0 JSON_PIN=3.3.2 RUBY_CDDL_PIN=0.12.14 RUST_CDDL_PIN=0.10.7
readonly TIMEOUT=20
readonly TAB=$'\t' US=$'\x1f'

: "${RUBY_CDDL:?set RUBY_CDDL to bin/cddl of the cddl gem}"
: "${RUST_CDDL:?set RUST_CDDL to the Rust cddl binary}"

# Refuse other versions: a verdict column is only meaningful for the pinned tools.
ruby_version=$(ruby -e 'print RUBY_VERSION')
json_version=$(ruby -rjson -e 'print JSON::VERSION')
ruby_cddl_version=$( (ruby "$RUBY_CDDL" 2>&1 || true) | sed -n 's/^cddl tool version //p')
rust_cddl_version=$("$RUST_CDDL" --version | sed -n 's/^cddl //p')
if [[ $ruby_version != "$RUBY_PIN" || $json_version != "$JSON_PIN" ||
  $ruby_cddl_version != "$RUBY_CDDL_PIN" || $rust_cddl_version != "$RUST_CDDL_PIN" ]]; then
  echo "refusing: need cddl $RUBY_CDDL_PIN (Ruby $RUBY_PIN, json $JSON_PIN) and cddl $RUST_CDDL_PIN;" \
    "found cddl $ruby_cddl_version (Ruby $ruby_version, json $json_version) and cddl $rust_cddl_version" >&2
  exit 2
fi

# Ruby: 0 valid, 65 CDDL parse error, 1 invalid or any Ruby exception (research-prior §1.4).
ruby_verdict() { # exit status, log
  if (($1 == 0)); then echo PASS
  elif (($1 == 124)); then echo TIMEOUT
  elif (($1 == 65)); then echo SCHEMA
  elif (($1 == 1)) && grep -q 'CDDL validation failure' "$2"; then echo FAIL
  # A crash while the schema is processed, before any instance is looked at, rejects the schema.
  elif grep -qE "CDDL::Parser#(rules|r_process|type1|grpent)'" "$2" &&
    ! grep -q 'CDDL::Parser#validate1' "$2"; then echo SCHEMA
  else echo CRASH; fi
}

# Rust with --ci: 0 valid, 1 invalid; panics and stack overflows abort.
rust_verdict() { # exit status, log
  if (($1 == 124)); then echo TIMEOUT
  elif grep -qE 'panicked at|overflowed its stack|fatal runtime error' "$2"; then echo CRASH
  elif (($1 == 0)) && grep -q 'is successful' "$2"; then echo PASS
  elif grep -q 'Validation of .* failed' "$2"; then echo FAIL
  elif grep -q '^Error: ' "$2" && ! grep -q 'Root type for validation' "$2"; then echo SCHEMA
  else echo CRASH; fi
}

work=$(mktemp -d "${TMPDIR:-/tmp}/cddl-diff.XXXXXX")
cleanup() { rm -f "$work"/*; rmdir "$work"; }
trap cleanup EXIT

status=0
[[ $# -gt 0 ]] || set -- "$(dirname "$0")/../../Tests/CDDLTests/Differential/manifest.tsv"
for manifest in "$@"; do
  dir=$(cd "$(dirname "$manifest")" && pwd)

  # The rule is selected by prepending `<root> = <rule>`, with a name no schema defines
  # (the collected RFC 9052 CDDL already starts with `start = ...`).
  while :; do
    root="cddl-diff-root-$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
    if ! grep -v '^#' "$manifest" | grep -qF -- "$root" &&
      ! grep -rqF -- "$root" "$dir/schemas" 2>/dev/null; then break; fi
  done

  out="$work/manifest.tsv"
  : >"$out"
  stale=()
  header_seen=0
  while IFS= read -r line || [[ -n $line ]]; do
    if [[ $line == '# root: '* ]]; then echo "# root: $root" >>"$out"; continue; fi
    if [[ $line == '#'* || -z $line || $header_seen == 0 ]]; then
      [[ $line == '#'* || -z $line ]] || header_seen=1
      printf '%s\n' "$line" >>"$out"
      continue
    fi
    # U+001F instead of the tab keeps empty fields: `read` folds runs of whitespace separators.
    IFS=$US read -r id schema rule instance _ _ expected note <<<"${line//$TAB/$US}"

    s="$work/s.cddl"
    : >"$s"
    [[ -z $rule ]] || printf '%s = %s\n' "$root" "$rule" >>"$s"
    case $schema in
      schemas/*) cat "$dir/$schema" >>"$s" ;;
      *) printf '%s\n' "$schema" >>"$s" ;;
    esac
    case $instance in
      instances/*) i="$work/i.json" flag=--json; cp "$dir/$instance" "$i" ;;
      *) i="$work/i.cbor" flag=--cbor; printf '%s' "$instance" | xxd -r -p >"$i" ;;
    esac

    rc=0
    timeout "$TIMEOUT" ruby "$RUBY_CDDL" "$s" validate "$i" </dev/null >"$work/rb" 2>&1 || rc=$?
    rb=$(ruby_verdict "$rc" "$work/rb")
    rc=0
    timeout "$TIMEOUT" "$RUST_CDDL" --ci validate --cddl "$s" "$flag" "$i" </dev/null >"$work/rs.raw" 2>&1 || rc=$?
    sed $'s/\033\\[[0-9;]*[A-Za-z]//g' "$work/rs.raw" >"$work/rs"
    rs=$(rust_verdict "$rc" "$work/rs")

    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$schema" "$rule" "$instance" "$rb" "$rs" \
      "$expected" "$note" >>"$out"
    printf '%-40s ruby=%-8s rust=%-8s expected=%s\n' "$id" "$rb" "$rs" "$expected" >&2
    if [[ -z $note && -n $expected && ($rb != "$expected" || $rs != "$expected") ]]; then
      stale+=("$id")
    fi
  done <"$manifest"
  mv "$out" "$manifest"

  if ((${#stale[@]} > 0)); then
    echo "$manifest: rows without a note that no longer agree: ${stale[*]}" >&2
    status=1
  fi
done
exit "$status"
