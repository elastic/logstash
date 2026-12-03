# Logstash version bump pipeline

Bumps the Logstash version on a release branch, merges the bump without a human for patch releases, builds DRA artifacts, and waits until they are published.

## At a glance

| | |
| --- | --- |
| Platform | Buildkite |
| Pipeline | [`logstash-version-bump`](https://buildkite.com/elastic/logstash-version-bump) |
| Source | [`version_bump_pipeline.yml`](../version_bump_pipeline.yml) |
| Trigger | Triggered by the central version bump orchestrator; the GitHub provider has code-trigger builds disabled. |

## Purpose

Unified release needs every product's artifacts at the new version as soon as possible after a release. For a patch release this pipeline does the whole job: it opens the bump PR, merges it once CI passes, builds the staging and snapshot DRA artifacts on the release branch, and waits for them to be published. Minor releases still pause for a human.

## When it runs

The orchestrator starts a build with `NEW_VERSION`, `BRANCH`, and `WORKFLOW`. There is no schedule.

## Execution flow

```mermaid
flowchart TD
  validate[Validate parameters] --> patch{WORKFLOW}
  patch -->|patch| updatecli[updatecli opens bump PR as vault app]
  patch -->|minor| minorAction[Dispatch bump-minor-logstash workflow]
  updatecli --> merge[Verify PR, wait for CI, approve, merge]
  merge --> dra[Trigger DRA staging and snapshot on BRANCH]
  dra --> fetch[Fetch DRA artifacts]
  minorAction --> approval[Operator unblock]
  approval --> fetch
```

| Job or step | Runs when | What it does |
| --- | --- | --- |
| Validate trigger parameters | Always | Checks `NEW_VERSION` is `X.Y.Z`, matches `BRANCH`, and fits `WORKFLOW`. |
| Bump version patch | `WORKFLOW == patch` | [`run-updatecli.sh`](../scripts/version-bump/run-updatecli.sh) applies [`bump-logstash-version.yml`](../../.ci/updatecli/bump-logstash-version.yml) with the pipeline's vault token, so the PR is authored by `elastic-vault-github-plugin-prod[bot]`. |
| Bump version minor | `WORKFLOW == minor` | Dispatches `bump-minor-logstash.yml`. |
| Merge version bump PR | patch, `AUTO_MERGE != false` | [`merge-bump-pr.sh`](../scripts/version-bump/merge-bump-pr.sh), described below. |
| DRA approval block | minor, or `AUTO_MERGE == false` | Pauses until an operator confirms the PR is merged and DRA builds are running. |
| DRA staging / snapshot | patch, `AUTO_MERGE != false`, `DRY_RUN != true` | Triggers `logstash-dra-staging-pipeline` and `logstash-dra-snapshot-pipeline` on `BRANCH` and waits for them. |
| Fetch DRA Artifacts | Always | `elastic/version-bump-dra` polls the staging and snapshot manifests for `BRANCH` until they report `NEW_VERSION`. |

### Merging the patch bump

Release branches require one approving review and have no required status checks, so the merge step provides both gates itself:

1. Find the open PR from `updatecli_<BRANCH>_logstash/version-updates-<BRANCH>` into `BRANCH`. If there is none and `versions.yml` already has `NEW_VERSION`, the step succeeds, so a rerun is safe.
2. [`verify-bump-pr.sh`](../scripts/version-bump/verify-bump-pr.sh) checks the PR is the bump and nothing else: author and every commit are the vault app, head branch and title are the expected ones, only `versions.yml` and `Gemfile.jruby-*.lock.release` change, and every changed line swaps an older `BRANCH.x` version of `logstash` / `logstash-core` for `NEW_VERSION`.
3. Wait up to 90 minutes for `buildkite/logstash-pull-request-pipeline` to report success on the head commit. Only statuses posted by `buildkite-limited-access[bot]` are trusted.
4. Dispatch [`approve-version-bump.yml`](../../.github/workflows/approve-version-bump.yml) on `main`. It verifies the PR again and approves the exact head commit as `github-actions[bot]`; a token cannot approve its own PR.
5. Squash merge with `--match-head-commit`, so a commit pushed after verification makes the merge fail.

If the step fails after the approval exists, it dismisses the approval and closes the PR. Release branches keep approvals when new commits are pushed, so an approved PR must not be left open.

## Inputs, outputs, and access

| Item | Details |
| --- | --- |
| Inputs | `NEW_VERSION`, `BRANCH`, `WORKFLOW` (`patch` or `minor`). Optional for patch: `AUTO_MERGE=false` (manual review, merge, and DRA trigger as before) and `DRY_RUN=true` (`updatecli diff`, verify and wait for CI without approving or merging, no DRA builds, DRA fetch in dry-run mode). |
| Outputs | A merged bump PR, DRA staging and snapshot builds on `BRANCH`, a Buildkite annotation with the PR outcome, and Slack notifications in `#logstash-build`. |
| Access | The vault token (`elastic/vault-github-token`) is scoped to this pipeline with `actions`, `contents`, and `pull_requests` write on `elastic/logstash`. `elastic/gh-cli` installs `gh`. |
| Concurrency | One merge step per `BRANCH` at a time. |
| Failure handling | The merge step times out after 150 minutes. DRA fetch has a 480-minute timeout, automatic retries on any exit status, and manual retry permission after success. |

## Operational notes

- When the merge step fails, the annotation says why. Typical causes: the PR pipeline failed (retry it, then retry the step), or the verification rejected the diff (review and merge by hand, then trigger the DRA pipelines and let the fetch step finish).
- To run with a human in the loop, trigger with `AUTO_MERGE=false`.
- The manual [`bump-logstash.yml`](../../.github/workflows/bump-logstash.yml) workflow uses the same updatecli policy but opens the PR as `github-actions[bot]`, which the automated approval does not accept.

## Sources

- Pipeline: [`version_bump_pipeline.yml`](../version_bump_pipeline.yml)
- Scripts: [`run-updatecli.sh`](../scripts/version-bump/run-updatecli.sh), [`merge-bump-pr.sh`](../scripts/version-bump/merge-bump-pr.sh), [`verify-bump-pr.sh`](../scripts/version-bump/verify-bump-pr.sh)
- Approval workflow: [`approve-version-bump.yml`](../../.github/workflows/approve-version-bump.yml)
- Minor workflow: [`bump-minor-logstash.yml`](../../.github/workflows/bump-minor-logstash.yml)
- Live pipeline: [Buildkite](https://buildkite.com/elastic/logstash-version-bump)
