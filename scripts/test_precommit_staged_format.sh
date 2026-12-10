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
mkdir -p "$fixture/.dart_tool"
printf '%s\n' '{"configVersion":2,"packages":[],"languageVersion":"3.7"}' >"$fixture/.dart_tool/package_config.json"
git -C "$fixture" add .dart_tool/package_config.json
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

expect_hook() {
  local expected="$1"
  local label="$2"
  local actual=0
  cd "$fixture"
  if ! .githooks/pre-commit; then
    actual=1
  fi
  cd "$repo_root"
  if [ "$actual" -ne "$expected" ]; then
    printf 'FAIL %s: expected hook exit %s, got %s\n' "$label" "$expected" "$actual" >&2
    exit 1
  fi
  printf 'PASS %s: hook exit %s\n' "$label" "$actual"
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
expect_hook 1 'staged bad content is rejected'

reset_fixture
stage_dart 'lib/含 空格/举例.dart' "$good_sample"
printf '%s\n' "$bad_sample" >"$fixture/lib/含 空格/举例.dart"
expect_hook 0 'staged good content ignores working tree drift'

reset_fixture
stage_dart 'lib/bad.dart' "$bad_sample"
printf '%s\n' "$good_sample" >"$fixture/lib/bad.dart"
expect_hook 1 'staged bad content wins over working tree fix'

reset_fixture
stage_dart 'lib/good.dart' "$good_sample"
expect_commit 0 'commit with staged good Dart file succeeds'

reset_fixture
printf 'intentional staged non-Dart change\n' >"$fixture/README.md"
git -C "$fixture" add README.md
expect_hook 0 'no staged Dart changes skip formatter'

reset_fixture
cat >"$fixture/analysis_options.yaml" <<'YAML'
formatter:
  page_width: 40
YAML
git -C "$fixture" add analysis_options.yaml
git -C "$fixture" commit -qm 'record formatter config' --no-verify
context_good='void main() {
  print("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa");
}'
stage_dart 'lib/context.dart' "$context_good"
expect_hook 1 'analysis_options page width is honored'

reset_fixture
cat >"$fixture/.dart_tool/package_config.json" <<'PACKAGE_CONFIG'
{
  "configVersion": 2,
  "packages": [],
  "languageVersion": "3.7"
}
PACKAGE_CONFIG
git -C "$fixture" add .dart_tool/package_config.json
git -C "$fixture" commit -qm 'record package config' --no-verify
stage_dart 'lib/language.dart' '// @dart=2.19
void main(){var value=1;print(value);}'
expect_hook 1 'staged language override is honored'

printf 'ALL_PRECOMMIT_STAGED_FORMAT_TESTS_PASSED\n'