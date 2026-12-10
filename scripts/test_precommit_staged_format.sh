#!/usr/bin/env bash
# 合成回归：用真实 dart formatter 验证 pre-commit 只按暂存 blob 判定格式。
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
hook="$repo_root/.githooks/pre-commit"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fixture="$work/fixture"
mkdir -p "$fixture"
git -C "$fixture" init -q
git -C "$fixture" config user.name 'Hook Regression'
git -C "$fixture" config user.email 'hook-regression@example.invalid'
git -C "$fixture" config core.autocrlf false

cat >"$fixture/pubspec.yaml" <<'PUBSPEC'
environment:
  sdk: '>=3.7.0 <4.0.0'
PUBSPEC
mkdir -p "$fixture/.dart_tool"
cat >"$fixture/.dart_tool/package_config.json" <<'PACKAGE_CONFIG'
{
  "configVersion": 2,
  "packages": [],
  "languageVersion": "3.7"
}
PACKAGE_CONFIG
git -C "$fixture" add pubspec.yaml .dart_tool/package_config.json
git -C "$fixture" commit -qm baseline --no-verify

reset_fixture() {
  git -C "$fixture" reset -q --hard HEAD
  git -C "$fixture" clean -qfd
  git -C "$fixture" config core.hooksPath .githooks
  mkdir -p "$fixture/.githooks"
  cp "$hook" "$fixture/.githooks/pre-commit"
  chmod +x "$fixture/.githooks/pre-commit"
}

stage_dart() {
  local rel="$1"
  local content="$2"
  mkdir -p "$fixture/$(dirname "$rel")"
  printf '%s\n' "$content" >"$fixture/$rel"
  git -C "$fixture" add -- "$rel"
}

expect_commit() {
  local expected="$1"
  local label="$2"
  local actual=0
  if ! git -C "$fixture" commit -m "test: $label"; then
    actual=1
  fi
  if [ "$actual" -ne "$expected" ]; then
    printf 'FAIL %s: expected commit exit %s, got %s\n' "$label" "$expected" "$actual" >&2
    exit 1
  fi
  printf 'PASS %s: commit exit %s\n' "$label" "$actual"
}

bad_sample='void main(){var value=1;print(value);}'
good_sample='void main() {
  var value = 1;
  print(value);
}'

reset_fixture
stage_dart 'lib/a.dart' "$bad_sample"
expect_commit 1 'staged bad and working bad are rejected'

reset_fixture
stage_dart 'lib/含 空格/举例.dart' "$good_sample"
printf '%s\n' "$bad_sample" >"$fixture/lib/含 空格/举例.dart"
expect_commit 0 'staged good and working bad are allowed'
git -C "$fixture" show 'HEAD:lib/含 空格/举例.dart' | grep -F 'var value = 1;' >/dev/null
printf 'PASS commit keeps staged blob rather than working tree copy\n'

reset_fixture
stage_dart 'lib/bad.dart' "$bad_sample"
printf '%s\n' "$good_sample" >"$fixture/lib/bad.dart"
expect_commit 1 'staged bad and working good are rejected'

reset_fixture
stage_dart 'lib/good.dart' "$good_sample"
expect_commit 0 'staged good and working good are allowed'

reset_fixture
printf 'intentional staged non-Dart change\n' >"$fixture/README.md"
git -C "$fixture" add README.md
expect_commit 0 'no staged Dart changes skip formatter'

reset_fixture
cat >"$fixture/analysis_options.yaml" <<'YAML'
formatter:
  page_width: 40
YAML
cat >"$fixture/.dart_tool/package_config.json" <<'PACKAGE_CONFIG'
{
  "configVersion": 2,
  "packages": [],
  "languageVersion": "3.7"
}
PACKAGE_CONFIG
git -C "$fixture" add analysis_options.yaml .dart_tool/package_config.json
git -C "$fixture" commit -qm 'record formatter context' --no-verify
context_good='void main() {
  print("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa");
}'
stage_dart 'lib/context.dart' "$context_good"
expect_commit 1 'analysis_options page width changes formatter decision'
stage_dart 'lib/context.dart' '// @dart=2.19
void main(){var value=1;print(value);}'
expect_commit 1 'staged language override is honored'

printf 'ALL_PRECOMMIT_STAGED_FORMAT_TESTS_PASSED\n'