#!/usr/bin/env bash

# Offline tests for verify-bump-pr.sh. A fake `gh` on PATH serves fixture JSON
# and diffs instead of calling GitHub. Needs bash and jq.
#
# Usage: .buildkite/scripts/version-bump/test-verify-bump-pr.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERIFY="${SCRIPT_DIR}/verify-bump-pr.sh"
BOT="elastic-vault-github-plugin-prod[bot]"
BASE_SHA="$(printf 'a%.0s' {1..40})"
HEAD_SHA="$(printf 'b%.0s' {1..40})"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin"

# Fake gh: `gh api PATH --jq EXPR` runs jq on pull.json or compare.json,
# `gh api -H "Accept: ...diff" PATH` prints compare.diff.
cat > "$WORK/bin/gh" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
[[ "${1:-}" == "api" ]] || { echo "fake gh: unsupported: $*" >&2; exit 2; }
shift
path="" jq_expr="" accept=""
while (( $# )); do
  case "$1" in
    --jq) jq_expr="$2"; shift 2 ;;
    -H) accept="$2"; shift 2 ;;
    *) path="$1"; shift ;;
  esac
done
case "$path" in
  repos/*/pulls/*) file="$FIXTURES/pull.json" ;;
  repos/*/compare/*) file="$FIXTURES/compare.json" ;;
  *) echo "fake gh: unexpected path $path" >&2; exit 2 ;;
esac
if [[ "$accept" == *diff* ]]; then
  cat "$FIXTURES/compare.diff"
elif [[ -n "$jq_expr" ]]; then
  jq -r "$jq_expr" "$file"
else
  cat "$file"
fi
FAKE
chmod +x "$WORK/bin/gh"

VERSIONS_DIFF='diff --git a/versions.yml b/versions.yml
index 2bcb7402bb..3c2b5c39ac 100644
--- a/versions.yml
+++ b/versions.yml
@@ -1,7 +1,7 @@
 ---
-logstash: 9.5.7
-logstash-core: 9.5.7
+logstash: 9.5.8
+logstash-core: 9.5.8
 logstash-core-plugin-api: 2.1.16'

LOCKFILE_DIFF='diff --git a/Gemfile.jruby-3.4.lock.release b/Gemfile.jruby-3.4.lock.release
index 3cb45acbe7..7c54e9c1cd 100644
--- a/Gemfile.jruby-3.4.lock.release
+++ b/Gemfile.jruby-3.4.lock.release
@@ -2,12 +2,12 @@ PATH
   specs:
     logstash-core-plugin-api (2.1.16-java)
-      logstash-core (= 9.5.7)
+      logstash-core (= 9.5.8)

 PATH
   remote: logstash-core
   specs:
-    logstash-core (9.5.7-java)
+    logstash-core (9.5.8-java)
       clamp (~> 1, >= 1.3.3)'

# Writes a clean bump (versions.yml plus one lockfile) to $FIXTURES.
reset_fixtures() {
  export FIXTURES="$WORK/case"
  rm -rf "$FIXTURES"
  mkdir -p "$FIXTURES"
  jq -n --arg bot "$BOT" --arg base "$BASE_SHA" --arg head "$HEAD_SHA" '{
    state: "open", draft: false, user: {login: $bot}, title: "Bump logstash version 9.5.8",
    base: {ref: "9.5", sha: $base},
    head: {ref: "updatecli_9.5_logstash/version-updates-9.5", sha: $head, repo: {full_name: "elastic/logstash"}}
  }' > "$FIXTURES/pull.json"
  jq -n --arg bot "$BOT" --arg head "$HEAD_SHA" '{
    status: "ahead", total_commits: 1,
    commits: [{sha: $head, author: {login: $bot}}],
    files: [
      {filename: "Gemfile.jruby-3.4.lock.release", status: "modified"},
      {filename: "versions.yml", status: "modified"}
    ]
  }' > "$FIXTURES/compare.json"
  printf '%s\n%s\n' "$LOCKFILE_DIFF" "$VERSIONS_DIFF" > "$FIXTURES/compare.diff"
}

edit_json() {
  local file="$FIXTURES/$1" filter="$2"
  jq "$filter" "$file" > "$file.new" && mv "$file.new" "$file"
}

# Applies a sed expression to the fixture diff.
edit_diff() {
  sed -e "$1" "$FIXTURES/compare.diff" > "$FIXTURES/compare.diff.new"
  mv "$FIXTURES/compare.diff.new" "$FIXTURES/compare.diff"
}

passed=0
failed=0

# expect pass|fail <name> [message substring]; the case's fixtures are set up
# by the caller between reset_fixtures and expect.
expect() {
  local want="$1" name="$2" message="${3:-}" output status=0
  output=$(PATH="$WORK/bin:$PATH" GH_TOKEN=fake PR_NUMBER=1 BRANCH="${CASE_BRANCH:-9.5}" \
    NEW_VERSION="${CASE_VERSION:-9.5.8}" HEAD_SHA="$HEAD_SHA" "$VERIFY" 2>&1) || status=$?
  local ok=true
  if [[ "$want" == "pass" ]]; then
    [[ $status -eq 0 ]] || ok=false
  else
    [[ $status -ne 0 && "$output" == *"$message"* ]] || ok=false
  fi
  if $ok; then
    passed=$((passed + 1))
    echo "ok   - ${name}"
  else
    failed=$((failed + 1))
    echo "FAIL - ${name}: wanted ${want} ${message:+matching \"${message}\" }but got exit ${status}"
    while IFS= read -r line; do echo "       ${line}"; done <<< "$output"
  fi
  unset CASE_BRANCH CASE_VERSION
}

# --- accepted
reset_fixtures
expect pass "clean bump with lockfile"

reset_fixtures
edit_json compare.json '.files |= map(select(.filename == "versions.yml"))'
printf '%s\n' "$VERSIONS_DIFF" > "$FIXTURES/compare.diff"
expect pass "clean bump without lockfile"

reset_fixtures
edit_json compare.json '.total_commits = 2 | .commits += [.commits[0]] | .status = "diverged"'
expect pass "two bot commits on a diverged branch"

# --- inputs
reset_fixtures
CASE_VERSION=9.4.8
expect fail "version not on branch" "is not on branch"

reset_fixtures
CASE_VERSION=9.5.0
expect fail "minor version" "is not a patch version"

# --- pull request metadata
reset_fixtures
edit_json pull.json '.head.sha = "cccccccccccccccccccccccccccccccccccccccc"'
expect fail "head moved since it was checked" "PR head is"

reset_fixtures
edit_json pull.json '.user.login = "someone"'
expect fail "PR author" "PR author is someone"

reset_fixtures
edit_json pull.json '.state = "closed"'
expect fail "closed PR" "PR is closed"

reset_fixtures
edit_json pull.json '.draft = true'
expect fail "draft PR" "PR is a draft"

reset_fixtures
edit_json pull.json '.head.repo.full_name = "someone/logstash"'
expect fail "PR from a fork" "PR head repo"

reset_fixtures
edit_json pull.json '.head.ref = "other-branch"'
expect fail "head branch" "PR head branch"

reset_fixtures
edit_json pull.json '.title = "Bump logstash version 9.5.9"'
expect fail "title" "PR title"

# --- commits and files
reset_fixtures
edit_json compare.json '.status = "behind"'
expect fail "compare status" "is behind"

reset_fixtures
edit_json compare.json '.commits += [{sha: "d", author: {login: "someone"}}] | .total_commits = 2'
expect fail "commit by another author" "not authored by"

reset_fixtures
edit_json compare.json '.files += [{filename: "Gemfile", status: "modified"}] | .files |= .[1:]'
expect fail "extra file" "unexpected file changed: Gemfile"

reset_fixtures
edit_json compare.json '.files[0].status = "added"'
expect fail "added file" "is added, expected modified"

reset_fixtures
edit_json compare.json '.files[1] = {filename: "Gemfile.jruby-3.1.lock.release", status: "modified"}'
expect fail "two lockfiles" "expected at most 1"

# --- diff lines
reset_fixtures
edit_diff 's/^ logstash-core-plugin-api: 2.1.16$/-logstash-core-plugin-api: 2.1.16\
+logstash-core-plugin-api: 2.1.17/'
expect fail "other key in versions.yml" "unexpected change in versions.yml"

reset_fixtures
edit_diff 's/^+logstash: 9.5.8$/+logstash: 9.5.9/'
expect fail "added version is not NEW_VERSION" "added line uses 9.5.9"

reset_fixtures
edit_diff 's/^-logstash: 9.5.7$/-logstash: 9.5.9/'
expect fail "removed version is newer" "removed line has 9.5.9"

reset_fixtures
edit_diff 's/^-logstash-core: 9.5.7$/-logstash: 9.5.7/; s/^+logstash-core: 9.5.8$/+logstash: 9.5.8/'
expect fail "versions.yml key swapped" "versions.yml logstash:"

reset_fixtures
edit_diff 's/^+      logstash-core (= 9.5.8)$/+    logstash-core (9.5.8-java)/'
expect fail "lockfile entry kind swapped" "lockfile logstash-core"

reset_fixtures
edit_diff 's/^+      logstash-core (= 9.5.8)$/+      logstash-core (>= 9.5.8)/'
expect fail "lockfile dependency constraint changed" "unexpected change in Gemfile.jruby-3.4.lock.release"

reset_fixtures
edit_diff 's/^ PATH$/+gem "evil"/'
expect fail "extra lockfile line" "unexpected change in Gemfile.jruby-3.4.lock.release"

echo
echo "${passed} passed, ${failed} failed"
[[ $failed -eq 0 ]]
