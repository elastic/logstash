#!/usr/bin/env bash

# Checks that a pull request is exactly the automated patch version bump and
# nothing else. Used by merge-bump-pr.sh (Buildkite) before asking for approval
# and by .github/workflows/approve-version-bump.yml right before approving.
#
# Commits, files and diff are read from the compare API for the fixed range
# <base sha>...<HEAD_SHA>, so everything checked belongs to HEAD_SHA even if
# the PR branch moves while this runs.
#
# Required env:
#   GH_TOKEN      token with read access to the repository
#   PR_NUMBER     pull request number
#   BRANCH        release branch, e.g. 9.5
#   NEW_VERSION   version the PR bumps to, e.g. 9.5.9
#   HEAD_SHA      expected head commit of the PR
# Optional env:
#   REPO          defaults to elastic/logstash
#
# Exits non-zero with a reason when any check fails.

set -euo pipefail

REPO="${REPO:-elastic/logstash}"
BOT_LOGIN="elastic-vault-github-plugin-prod[bot]"

fail() {
  echo "verify-bump-pr: $*" >&2
  exit 1
}

: "${PR_NUMBER:?PR_NUMBER is required}"
: "${BRANCH:?BRANCH is required}"
: "${NEW_VERSION:?NEW_VERSION is required}"
: "${HEAD_SHA:?HEAD_SHA is required}"

[[ "$PR_NUMBER" =~ ^[0-9]+$ ]] || fail "PR_NUMBER '$PR_NUMBER' is not a number"
[[ "$BRANCH" =~ ^[0-9]+\.[0-9]+$ ]] || fail "BRANCH '$BRANCH' is not a release branch"
[[ "$NEW_VERSION" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]] || fail "NEW_VERSION '$NEW_VERSION' is not X.Y.Z"
new_patch="${BASH_REMATCH[3]}"
[[ "${BASH_REMATCH[1]}.${BASH_REMATCH[2]}" == "$BRANCH" ]] || fail "NEW_VERSION $NEW_VERSION is not on branch $BRANCH"
[[ "$new_patch" -gt 0 ]] || fail "NEW_VERSION $NEW_VERSION is not a patch version"
[[ "$HEAD_SHA" =~ ^[0-9a-f]{40}$ ]] || fail "HEAD_SHA '$HEAD_SHA' is not a commit sha"

expected_head_ref="updatecli_${BRANCH}_logstash/version-updates-${BRANCH}"
expected_title="Bump logstash version ${NEW_VERSION}"

# --- pull request metadata
pr_fields=$(gh api "repos/${REPO}/pulls/${PR_NUMBER}" --jq '[
  .state, (.draft|tostring), .user.login, .base.ref, .base.sha, .head.ref,
  .head.sha, .head.repo.full_name, .title
] | join("\n")')
{
  read -r state
  read -r draft
  read -r author
  read -r base_ref
  read -r base_sha
  read -r head_ref
  read -r head_sha
  read -r head_repo
  IFS= read -r title
} <<< "$pr_fields"

[[ "$state" == "open" ]] || fail "PR is $state, expected open"
[[ "$draft" == "false" ]] || fail "PR is a draft"
[[ "$author" == "$BOT_LOGIN" ]] || fail "PR author is $author, expected $BOT_LOGIN"
[[ "$base_ref" == "$BRANCH" ]] || fail "PR base is $base_ref, expected $BRANCH"
[[ "$head_repo" == "$REPO" ]] || fail "PR head repo is $head_repo, expected $REPO"
[[ "$head_ref" == "$expected_head_ref" ]] || fail "PR head branch is $head_ref, expected $expected_head_ref"
[[ "$head_sha" == "$HEAD_SHA" ]] || fail "PR head is $head_sha, expected $HEAD_SHA"
[[ "$title" == "$expected_title" ]] || fail "PR title is '$title', expected '$expected_title'"
[[ "$base_sha" =~ ^[0-9a-f]{40}$ ]] || fail "PR base sha '$base_sha' is not a commit sha"

# --- everything below comes from the fixed range base_sha...HEAD_SHA
compare="repos/${REPO}/compare/${base_sha}...${HEAD_SHA}"

compare_fields=$(gh api "$compare" --jq '[
  .status, (.total_commits|tostring), (.files|length|tostring)
] | join("\n")')
{
  read -r compare_status
  read -r total_commits
  read -r file_count
} <<< "$compare_fields"
[[ "$compare_status" == "ahead" || "$compare_status" == "diverged" ]] \
  || fail "compare ${base_sha}...${HEAD_SHA} is $compare_status"
[[ "$total_commits" -ge 1 && "$total_commits" -le 20 ]] || fail "PR has $total_commits commits, expected 1 to 20"
[[ "$file_count" -ge 1 && "$file_count" -le 2 ]] || fail "PR changes $file_count files, expected 1 or 2"

# --- every commit is authored by the bot
other_authors=$(gh api "$compare" --jq ".commits[] | select(.author.login != \"${BOT_LOGIN}\") | .sha")
[[ -z "$other_authors" ]] || fail "PR has commits not authored by ${BOT_LOGIN}: ${other_authors//$'\n'/ }"

# --- only versions.yml and at most one release lockfile, only modified
files=$(gh api "$compare" --jq '.files[] | [.filename, .status] | @tsv')
lockfiles=0
while IFS=$'\t' read -r filename status; do
  [[ -z "$filename" ]] && continue
  [[ "$status" == "modified" ]] || fail "$filename is $status, expected modified"
  if [[ "$filename" =~ ^Gemfile\.jruby-[0-9.]+\.lock\.release$ ]]; then
    lockfiles=$((lockfiles + 1))
  elif [[ "$filename" != "versions.yml" ]]; then
    fail "unexpected file changed: $filename"
  fi
done <<< "$files"
[[ "$lockfiles" -le 1 ]] || fail "PR changes $lockfiles lockfiles, expected at most 1"

# --- every changed line is a logstash / logstash-core version swap
version_re='([0-9]+)\.([0-9]+)\.([0-9]+)'
check_version() {
  local sign="$1" line="$2" major="$3" minor="$4" patch="$5"
  local version="${major}.${minor}.${patch}"
  if [[ "$sign" == "+" ]]; then
    [[ "$version" == "$NEW_VERSION" ]] || fail "added line uses $version, expected $NEW_VERSION: $line"
  else
    [[ "${major}.${minor}" == "$BRANCH" && "$patch" -lt "$new_patch" ]] \
      || fail "removed line has $version, expected an older ${BRANCH}.x: $line"
  fi
}

# Each kind of line must be removed once and added once.
KIND_NAMES=("versions.yml logstash" "versions.yml logstash-core" "lockfile logstash-core (= X)" "lockfile logstash-core (X-java)")
added=(0 0 0 0)
removed=(0 0 0 0)
count_line() {
  local sign="$1" kind="$2"
  if [[ "$sign" == "+" ]]; then
    added[kind]=$(( added[kind] + 1 ))
  else
    removed[kind]=$(( removed[kind] + 1 ))
  fi
}

diff_text=$(gh api -H "Accept: application/vnd.github.v3.diff" "$compare")

current_file=""
while IFS= read -r line; do
  if [[ "$line" =~ ^diff\ --git\ a/([^ ]+)\ b/ ]]; then
    current_file="${BASH_REMATCH[1]}"
    continue
  fi
  [[ "$line" =~ ^(\+\+\+\ b/|---\ a/) ]] && continue
  [[ "$line" =~ ^[+-] ]] || continue

  sign="${line:0:1}"
  case "$current_file" in
    versions.yml)
      [[ "$line" =~ ^[+-](logstash|logstash-core):\ ${version_re}$ ]] \
        || fail "unexpected change in versions.yml: $line"
      key="${BASH_REMATCH[1]}"
      check_version "$sign" "$line" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" "${BASH_REMATCH[4]}"
      if [[ "$key" == "logstash" ]]; then count_line "$sign" 0; else count_line "$sign" 1; fi
      ;;
    Gemfile.jruby-*.lock.release)
      if [[ "$line" =~ ^[+-]\ {6}logstash-core\ \(=\ ${version_re}\)$ ]]; then
        check_version "$sign" "$line" "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}"
        count_line "$sign" 2
      elif [[ "$line" =~ ^[+-]\ {4}logstash-core\ \(${version_re}-java\)$ ]]; then
        check_version "$sign" "$line" "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}"
        count_line "$sign" 3
      else
        fail "unexpected change in $current_file: $line"
      fi
      ;;
    *)
      fail "unexpected change in ${current_file:-<unknown file>}: $line"
      ;;
  esac
done <<< "$diff_text"

expected=(1 1 "$lockfiles" "$lockfiles")
for kind in 0 1 2 3; do
  [[ "${removed[kind]}" -eq "${expected[kind]}" && "${added[kind]}" -eq "${expected[kind]}" ]] \
    || fail "${KIND_NAMES[kind]}: removed ${removed[kind]} and added ${added[kind]} lines, expected ${expected[kind]} of each"
done

echo "verify-bump-pr: PR #${PR_NUMBER} at ${HEAD_SHA} is a clean bump to ${NEW_VERSION}"
