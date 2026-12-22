#!/usr/bin/env bash

# Runs the patch version bump policy (.ci/updatecli/bump-logstash-version.yml)
# from Buildkite with the pipeline's vault token, so the bump PR is authored by
# elastic-vault-github-plugin-prod[bot]. That lets github-actions[bot] approve it
# (a token cannot approve its own PR). The same policy is still used by the
# manual bump-logstash.yml workflow.
#
# Required env:
#   GITHUB_TOKEN   vault token for the logstash-version-bump pipeline
#   BRANCH         release branch, e.g. 9.5
#   NEW_VERSION    version to bump to, e.g. 9.5.9
# Optional env:
#   DRY_RUN        "true" runs `updatecli diff` instead of `apply`

set -euo pipefail

: "${GITHUB_TOKEN:?GITHUB_TOKEN is required}"
: "${BRANCH:?BRANCH is required}"
: "${NEW_VERSION:?NEW_VERSION is required}"

UPDATECLI_VERSION="$(tr -d '[:space:]' < .updatecli-version)"
[[ "$UPDATECLI_VERSION" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "bad .updatecli-version: $UPDATECLI_VERSION" >&2; exit 1; }

case "$(uname -m)" in
  x86_64|amd64) arch="x86_64" ;;
  aarch64|arm64) arch="arm64" ;;
  *) echo "unsupported architecture $(uname -m)" >&2; exit 1 ;;
esac
asset="updatecli_Linux_${arch}.tar.gz"
base_url="https://github.com/updatecli/updatecli/releases/download/${UPDATECLI_VERSION}"

echo "--- :arrow_down: Installing updatecli ${UPDATECLI_VERSION}"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
curl -fsSL --retry 3 --retry-delay 5 -o "${work_dir}/${asset}" "${base_url}/${asset}"
curl -fsSL --retry 3 --retry-delay 5 -o "${work_dir}/checksums.txt" "${base_url}/checksums.txt"
(cd "$work_dir" && grep " ${asset}\$" checksums.txt | sha256sum -c -)
tar -xzf "${work_dir}/${asset}" -C "$work_dir" updatecli
"${work_dir}/updatecli" version

command="apply"
if [[ "${DRY_RUN:-false}" == "true" ]]; then
  command="diff"
fi

echo "--- :arrow_up: updatecli ${command}: logstash ${NEW_VERSION} on ${BRANCH}"
GITHUB_ACTOR="elastic-vault-github-plugin-prod[bot]" \
LOGSTASH_BRANCH="$BRANCH" \
LOGSTASH_VERSION="$NEW_VERSION" \
LOGSTASH_RELEASE_TRACK="" \
  "${work_dir}/updatecli" "$command" \
    --config .ci/updatecli/bump-logstash-version.yml \
    --values .ci/updatecli/values.d/scm.yml
