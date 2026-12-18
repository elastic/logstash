#!/usr/bin/env bash

# Merges the automated patch version bump PR without a human in the loop:
#   1. find the bump PR opened by run-updatecli.sh
#   2. verify it is exactly the version bump (verify-bump-pr.sh)
#   3. wait for buildkite/logstash-pull-request-pipeline to pass on its head commit
#   4. dispatch approve-version-bump.yml so github-actions[bot] approves that commit
#   5. squash merge, pinned to the verified head commit
#
# Release branches have no required status checks, so step 3 is the CI gate.
# If anything fails after the approval, the approval is dismissed and the PR is
# closed so a stale approval cannot be used to merge other changes.
#
# The vault token lives about an hour and is issued when the job starts. If CI
# is still running when this job's time budget runs out, the script exits with
# RETRY_EXIT_CODE and the pipeline retries the step, which starts with a fresh
# token. The step is safe to rerun: the same PR is found again and an existing
# approval on the same commit is reused.
#
# Required env:
#   GITHUB_TOKEN   vault token for the logstash-version-bump pipeline
#   BRANCH         release branch, e.g. 9.5
#   NEW_VERSION    version to bump to, e.g. 9.5.9
# Optional env:
#   DRY_RUN                   "true" to verify and wait for CI but not approve or merge
#   JOB_START                 epoch seconds when the job (and its token) started
#   JOB_BUDGET_SECONDS        token work allowed per job before retrying (default 2400)
#   APPROVAL_TIMEOUT_SECONDS  max wait for the approval (default 600)
#   POLL_INTERVAL_SECONDS     CI poll interval (default 60)
#   MAX_RETRIES               must match the step's automatic retry limit (default 3)

set -euo pipefail

REPO="elastic/logstash"
CI_CONTEXT="buildkite/logstash-pull-request-pipeline"
CI_CREATOR="buildkite-limited-access[bot]"
APPROVER="github-actions[bot]"
APPROVE_WORKFLOW="approve-version-bump.yml"
RETRY_EXIT_CODE=75

DRY_RUN="${DRY_RUN:-false}"
JOB_START="${JOB_START:-$(date +%s)}"
JOB_BUDGET_SECONDS="${JOB_BUDGET_SECONDS:-2400}"
APPROVAL_TIMEOUT_SECONDS="${APPROVAL_TIMEOUT_SECONDS:-600}"
POLL_INTERVAL_SECONDS="${POLL_INTERVAL_SECONDS:-60}"
MAX_RETRIES="${MAX_RETRIES:-3}"

: "${GITHUB_TOKEN:?GITHUB_TOKEN is required}"
: "${BRANCH:?BRANCH is required}"
: "${NEW_VERSION:?NEW_VERSION is required}"
export GH_TOKEN="$GITHUB_TOKEN"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HEAD_REF="updatecli_${BRANCH}_logstash/version-updates-${BRANCH}"

annotate() {
  local style="$1" message="$2"
  echo "$message"
  if command -v buildkite-agent >/dev/null 2>&1; then
    buildkite-agent annotate --style "$style" --context version-bump-merge "$message" || true
  fi
}

# Deadline for token work in this job: the job budget, or 10 minutes before the
# token expires when GitHub reports the expiry, whichever comes first.
deadline=$(( JOB_START + JOB_BUDGET_SECONDS ))
expiry=$(gh api -i rate_limit 2>/dev/null | tr -d '\r' \
  | sed -n 's/^[Gg]it[Hh]ub-[Aa]uthentication-[Tt]oken-[Ee]xpiration: //p' | head -n 1 || true)
if [[ -n "$expiry" ]] && expiry_epoch=$(date -d "$expiry" +%s 2>/dev/null); then
  echo "token expires at ${expiry}"
  if (( expiry_epoch - 600 < deadline )); then
    deadline=$(( expiry_epoch - 600 ))
  fi
fi
seconds_left() {
  echo $(( deadline - $(date +%s) ))
}

retry_with_fresh_token() {
  local reason="$1"
  if (( ${BUILDKITE_RETRY_COUNT:-0} >= MAX_RETRIES )); then
    annotate error "${reason} Out of retries, giving up."
    exit 1
  fi
  annotate warning "${reason} Retrying the step with a fresh token."
  exit "$RETRY_EXIT_CODE"
}

# --- 1. find the PR
echo "--- :mag: Looking for the version bump PR (${HEAD_REF} -> ${BRANCH})"
pr_number=$(gh api "repos/${REPO}/pulls?state=open&base=${BRANCH}&head=elastic:${HEAD_REF}" --jq '.[0].number // empty')

if [[ -z "$pr_number" ]]; then
  current=$(gh api "repos/${REPO}/contents/versions.yml?ref=${BRANCH}" --jq '.content' | base64 -d | sed -n 's/^logstash: //p')
  if [[ "$current" == "$NEW_VERSION" ]]; then
    annotate info "No open bump PR and versions.yml on ${BRANCH} is already ${NEW_VERSION}. Nothing to merge."
    exit 0
  fi
  if [[ "$DRY_RUN" == "true" ]]; then
    annotate info "DRY_RUN: no open bump PR for ${BRANCH} (versions.yml is ${current}). Nothing to check."
    exit 0
  fi
  annotate error "No open bump PR found for ${BRANCH} and versions.yml is ${current}, expected ${NEW_VERSION}."
  exit 1
fi

head_sha=$(gh api "repos/${REPO}/pulls/${pr_number}" --jq '.head.sha')
pr_url="https://github.com/${REPO}/pull/${pr_number}"
echo "Found ${pr_url} at ${head_sha}"

# --- 2. verify the diff
echo "--- :lock: Verifying the PR is only the version bump"
PR_NUMBER="$pr_number" HEAD_SHA="$head_sha" REPO="$REPO" "${SCRIPT_DIR}/verify-bump-pr.sh"

# --- 3. wait for CI, leaving enough token time for approval and merge
echo "--- :buildkite: Waiting for ${CI_CONTEXT} on ${head_sha}"
reserve=$(( APPROVAL_TIMEOUT_SECONDS + 120 ))
ci_state=""
poll=0
while true; do
  poll=$(( poll + 1 ))
  # statuses are newest first; only trust the Buildkite app as the poster
  ci_state=$(gh api --paginate "repos/${REPO}/commits/${head_sha}/statuses" \
    --jq "[.[] | select(.context == \"${CI_CONTEXT}\" and .creator.login == \"${CI_CREATOR}\") | .state][0] // empty")
  ci_state="${ci_state%%$'\n'*}"
  case "$ci_state" in
    success)
      echo "${CI_CONTEXT} passed"
      break
      ;;
    failure|error)
      annotate error "${CI_CONTEXT} reported ${ci_state} on ${pr_url}. Fix or retry the PR build, then retry this step."
      exit 1
      ;;
  esac
  if (( $(seconds_left) - POLL_INTERVAL_SECONDS < reserve )); then
    retry_with_fresh_token "${CI_CONTEXT} is still '${ci_state:-not reported}' on ${pr_url} after ${poll} polls."
  fi
  echo "poll ${poll}: ${CI_CONTEXT} is '${ci_state:-not reported}', sleeping ${POLL_INTERVAL_SECONDS}s"
  sleep "$POLL_INTERVAL_SECONDS"
done

if [[ "$DRY_RUN" == "true" ]]; then
  annotate info "DRY_RUN: ${pr_url} passed verification and CI. Would approve and merge ${head_sha}."
  exit 0
fi

if (( $(seconds_left) < reserve )); then
  retry_with_fresh_token "${CI_CONTEXT} passed on ${pr_url} but not enough token time is left to approve and merge."
fi

# --- 4. approval from a second identity
approval_ids() {
  gh api --paginate "repos/${REPO}/pulls/${pr_number}/reviews" \
    --jq ".[] | select(.user.login == \"${APPROVER}\" and .state == \"APPROVED\" and .commit_id == \"${head_sha}\") | .id"
}

cleanup_after_approval() {
  local status=$?
  [[ $status -eq 0 ]] && return
  echo "--- :rotating_light: Merge did not complete, revoking approval and closing ${pr_url}"
  for id in $(approval_ids || true); do
    gh api -X PUT "repos/${REPO}/pulls/${pr_number}/reviews/${id}/dismissals" \
      -f message="Automated merge failed in ${BUILDKITE_BUILD_URL:-the version bump build}; approval revoked." \
      -f event=DISMISS >/dev/null || echo "could not dismiss review ${id}"
  done
  gh pr close "$pr_number" --repo "$REPO" \
    --comment "Automated merge failed in ${BUILDKITE_BUILD_URL:-the version bump build}. Closed so the approval cannot be reused; re-run the version bump or open a new PR." \
    || echo "could not close ${pr_url}"
  annotate error "Automated merge of ${pr_url} failed; approval dismissed and PR closed."
}
# Armed before the approval is requested, not after it is seen: if the wait
# below times out, the approve run may still be queued or running and approve
# the commit after this job exits, so the PR is closed rather than left open
# where that late approval could be used.
trap cleanup_after_approval EXIT

echo "--- :white_check_mark: Requesting approval via ${APPROVE_WORKFLOW}"
if [[ -z "$(approval_ids)" ]]; then
  gh workflow run "$APPROVE_WORKFLOW" --repo "$REPO" --ref main \
    -f pr-number="$pr_number" \
    -f head-sha="$head_sha" \
    -f branch="$BRANCH" \
    -f new-version="$NEW_VERSION"

  max_polls=$(( (APPROVAL_TIMEOUT_SECONDS + 14) / 15 ))
  for (( poll = 1; poll <= max_polls; poll++ )); do
    sleep 15
    if [[ -n "$(approval_ids)" ]]; then
      break
    fi
    echo "poll ${poll}/${max_polls}: no approval yet"
  done
  if [[ -z "$(approval_ids)" ]]; then
    echo "Timed out after ${APPROVAL_TIMEOUT_SECONDS}s waiting for ${APPROVER} to approve ${head_sha}"
    exit 1
  fi
fi
echo "${APPROVER} approved ${head_sha}"

# --- 5. merge
echo "--- :twisted_rightwards_arrows: Merging ${pr_url}"
gh pr merge "$pr_number" --repo "$REPO" --squash --match-head-commit "$head_sha"

trap - EXIT
annotate success "Merged ${pr_url} (${NEW_VERSION} on ${BRANCH})."
