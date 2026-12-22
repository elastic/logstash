# approve-version-bump

Approves the automated patch version bump PR so the version bump pipeline can merge it without a human review.

## At a glance

| | |
| --- | --- |
| Platform | GitHub Actions |
| Source | [`approve-version-bump.yml`](../approve-version-bump.yml) |
| Trigger | `workflow_dispatch` on `main` by the [version bump pipeline](../../../.buildkite/docs/version_bump_pipeline.md) |

## Purpose

Release branches require one approving review. The bump PR is opened by `elastic-vault-github-plugin-prod[bot]`, which cannot approve its own PR, so this workflow approves it as `github-actions[bot]`.

## When it runs

Only when dispatched. The job is skipped unless it runs from `main` and was dispatched by `elastic-vault-github-plugin-prod[bot]`, which only the `logstash-version-bump` pipeline holds a token for.

## Execution flow

| Job or step | What it does |
| --- | --- |
| Checkout | Checks out `main` (never PR code) without persisting credentials. |
| Verify | Runs [`verify-bump-pr.sh`](../../../.buildkite/scripts/version-bump/verify-bump-pr.sh): the PR is open, authored only by the vault app, on the expected head branch with the expected title and head commit, and changes only `logstash` / `logstash-core` version lines in `versions.yml` and the release lockfile. |
| Approve | Creates an `APPROVE` review pinned to the verified head commit. |

## Inputs, outputs, and access

| Item | Details |
| --- | --- |
| Inputs | `pr-number`, `head-sha`, `branch`, `new-version`. All are validated by the verify script and passed through environment variables. |
| Outputs | One approving review on the PR. |
| Permissions | Workflow default is none; the job has `contents: read` and `pull-requests: write`. |
| Secrets | `GITHUB_TOKEN` only. |
| Timeout | 10 minutes, matching how long the pipeline waits for the approval. |

## Operational notes

The workflow does not merge. The pipeline merges with `--match-head-commit` after it sees the approval, and dismisses the approval and closes the PR if the merge does not complete.

## Sources

- Workflow: [`approve-version-bump.yml`](../approve-version-bump.yml)
- Verification: [`verify-bump-pr.sh`](../../../.buildkite/scripts/version-bump/verify-bump-pr.sh)
- Caller: [`merge-bump-pr.sh`](../../../.buildkite/scripts/version-bump/merge-bump-pr.sh)
