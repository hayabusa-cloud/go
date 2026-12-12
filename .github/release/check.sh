#!/usr/bin/env bash
set -euo pipefail

recipe_root=$(cd "$(dirname "$0")" && pwd)
export GOROOT=$1 GOTOOLCHAIN=local GOWORK=off GOARM64=v8.1,lse
target_os=$2
target_arch=$3
go_cmd="$GOROOT/bin/go"
check_dir=$(mktemp -d)
trap 'rm -rf "$check_dir"' EXIT

if [[ "$target_os/$target_arch" == "$("$go_cmd" env GOHOSTOS)/$("$go_cmd" env GOHOSTARCH)" ]]; then
  "$go_cmd" -C "$recipe_root/smoke" test -timeout 120s ./...
fi
if ! GOOS="$target_os" GOARCH="$target_arch" CGO_ENABLED=0 \
  "$go_cmd" -C "$recipe_root/smoke" test -c -timeout 120s -gcflags='code.hybscloud.com/atomix=-S -d=ssa/check/on' \
  -o "$check_dir/smoke.test" . 2> "$check_dir/codegen.txt"; then
  cat "$check_dir/codegen.txt" >&2
  exit 1
fi

# Inspect only the wrappers; test-generated functions may legitimately call.
awk '/^[^[:space:]]/ {show=($0 ~ /^code.hybscloud.com\/atomix\.[[:alnum:]_]+ STEXT/)} show' \
  "$check_dir/codegen.txt" > "$check_dir/intrinsics.txt"
test -s "$check_dir/intrinsics.txt"
if grep -E '[[:space:]]CALL[[:space:]]' "$check_dir/intrinsics.txt"; then
  echo 'Atomix intrinsic wrapper contains a call' >&2
  exit 1
fi

wrapper() {
  awk -v name="code.hybscloud.com/atomix.$1" \
    '$1 == name && $2 == "STEXT" {show=1; next} show && /^[^[:space:]]/ {exit} show' \
    "$check_dir/intrinsics.txt"
}

# Variable operands exercise native RMW lowering. Go's disassembler does
# not decode every ARM64 LSE instruction, so use the compiler assembly listing.
for check in \
  Add:XADDQ:LDADDALD Add32:XADDL:LDADDALW \
  Or:CMPXCHGQ:LDORALD Or32:CMPXCHGL:LDORALW \
  Xor:CMPXCHGQ:LDEORALD Xor32:CMPXCHGL:LDEORALW \
  And:CMPXCHGQ:LDCLRALD And32:CMPXCHGL:LDCLRALW; do
  IFS=: read -r name amd64_instruction arm64_instruction <<< "$check"
  wrapper "$name" > "$check_dir/operation.txt"
  case "$target_arch" in
    amd64) expected=(LOCK "$amd64_instruction") ;;
    arm64) expected=("$arm64_instruction") ;;
    *) echo "Unsupported intrinsic target: $target_arch" >&2; exit 1 ;;
  esac
  for instruction in "${expected[@]}"; do
    if ! grep -Eq "[[:space:]]$instruction([[:space:]]|$)" "$check_dir/operation.txt"; then
      echo "$name: missing $instruction on $target_os/$target_arch" >&2
      cat "$check_dir/operation.txt" >&2
      exit 1
    fi
  done
done

# LDADDAL needs a real destination for acquire ordering. Keep the old word
# for tickets and use a single conditional branch for the signed threshold.
if [[ "$target_arch" == arm64 ]]; then
  for name in Ticket TicketN AddDiscard AddBoth Threshold; do
    wrapper "$name" > "$check_dir/operation.txt"
    if ! awk -F '\t' -v name="$name" '
      $3 == "LDADDALD" { updates++; if ($4 !~ /, R([0-9]|[12][0-9]|30)$/) bad=1 }
      $3 == "ADD" { sums++; if ($4 ~ /^\$/) bad=1 }
      $3 == "SUB" || $3 == "DMB" { bad=1 }
      $3 ~ /^(B(EQ|NE|MI|PL|LT|LE|GT|GE)|CBN?Z|TBN?Z)$/ { branches++ }
      END {
        wantSum = name == "AddBoth" || name == "Threshold"
        exit (bad || updates != 1 || sums != wantSum || branches != (name == "Threshold"))
      }
    ' "$check_dir/operation.txt"; then
      echo "$name: unexpected LDADDALD result handling on $target_os/$target_arch" >&2
      cat "$check_dir/operation.txt" >&2
      exit 1
    fi
  done
fi

# Preserve identity constant folding as a single load and return. This also
# rejects missing wrappers, calls, RMW sequences, and added fences.
for check in \
  AddZero:MOVQ:LDAR AddZero32:MOVL:LDARW \
  OrZero:MOVQ:LDAR OrZero32:MOVL:LDARW \
  XorZero:MOVQ:LDAR XorZero32:MOVL:LDARW \
  AndAllOnes:MOVQ:LDAR AndAllOnes32:MOVL:LDARW; do
  IFS=: read -r name amd64_instruction arm64_instruction <<< "$check"
  wrapper "$name" > "$check_dir/operation.txt"
  case "$target_arch" in
    amd64) expected=$amd64_instruction ;;
    arm64) expected=$arm64_instruction ;;
  esac
  instructions=$(awk -F '\t' '$3 != "" && $3 !~ /^(TEXT|FUNCDATA|PCDATA)$/ {print $3}' \
    "$check_dir/operation.txt")
  if [[ "$instructions" != "$expected"$'\nRET' ]]; then
    echo "$name: identity folding must emit only $expected and RET on $target_os/$target_arch" >&2
    cat "$check_dir/operation.txt" >&2
    exit 1
  fi
done
