#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Job-started hook of the self-hosted runner (ADR-NNNN), installed root-owned
# at /usr/local/bin/kinolune-job-guard.sh and enabled by
# ACTIONS_RUNNER_HOOK_JOB_STARTED in the image. It runs before the first step
# of every job; a non-zero exit fails the job before any workflow code runs.
#
# This is the security boundary for the public repository: a pull request
# from a fork runs the fork's copy of the workflow and can put any `runs-on`
# there, so the trust check lives in the image, where a workflow cannot
# change it. Each container is ephemeral, so a rejected job leaves nothing
# behind.
#
# Tiers come from the runner's own registration name (kinolune-runner-<tier>-
# <slot>-<rand>, written to ~/.runner from the just-in-time config before any
# job; labels are fixed server-side by that config), never from variables a
# workflow could set:
#   main  push / workflow_dispatch / schedule on refs/heads/main only
#   pr    pull_request whose head and base are this repository, plus
#         push / workflow_dispatch on other branches of this repository
# Never: forks, pull_request_target, workflow_run, issue_comment, merge_group
# or any other event, and nothing triggered by Dependabot/Renovate (third-
# party dependency code). Main and PR tiers have separate caches.
set -uo pipefail

REPO="DenisHumen/kinolune"

deny() {
  echo "::error title=self-hosted runner refused this job::$* (tier ${KR_TIER:-unset}). Trusted jobs only, see tools/ci/self-hosted/README.md."
  exit 1
}

command -v jq >/dev/null || deny "jq missing in the image"
[ "${GITHUB_SERVER_URL:-}" = "https://github.com" ] || deny "server ${GITHUB_SERVER_URL:-unset}"
[ "${GITHUB_REPOSITORY:-}" = "$REPO" ] || deny "repository ${GITHUB_REPOSITORY:-unset}"
ev="${GITHUB_EVENT_NAME:-}"
ref="${GITHUB_REF:-}"
# The runner writes the payload here (work folder `_work`, see entrypoint).
payload="/home/runner/_work/_temp/_github_workflow/event.json"
[ -r "$payload" ] || deny "no event payload"
[ "$(jq -r '.repository.full_name // empty' "$payload")" = "$REPO" ] || deny "payload repository"

name="$(jq -r '.AgentName // empty' /home/runner/.runner 2>/dev/null)"
case "$name" in
  kinolune-runner-main-[0-9]*) KR_TIER=main ;;
  kinolune-runner-pr-[0-9]*) KR_TIER=pr ;;
  *) KR_TIER="" ;;
esac

# Cross-check the event name and ref against the payload, which the runner
# received from GitHub and a workflow cannot rewrite before this hook.
has() { [ "$(jq -r "$1 != null" "$payload")" = true ]; }
pref="$(jq -r '.ref // empty' "$payload")"
for k in .workflow_run .comment .issue .merge_group .check_suite .check_run; do
  has "$k" && deny "payload of a ${k#.} event"
done

is_dep_bot() {
  case "$1" in
    dependabot\[bot\] | dependabot-preview\[bot\] | renovate\[bot\]) return 0 ;;
  esac
  return 1
}
for a in "${GITHUB_ACTOR:-}" "${GITHUB_TRIGGERING_ACTOR:-}" \
  "$(jq -r '.sender.login // empty' "$payload")"; do
  is_dep_bot "$a" && deny "dependency bot $a"
done

case "${KR_TIER:-}" in
  main)
    case "$ev" in
      push | workflow_dispatch | schedule) ;;
      *) deny "event $ev" ;;
    esac
    [ "$ref" = "refs/heads/main" ] || deny "ref $ref"
    has .pull_request && deny "pull request payload"
    case "$ev" in
      schedule) has .schedule || deny "schedule without a schedule payload" ;;
      *) [ "$pref" = "refs/heads/main" ] || deny "payload ref $pref" ;;
    esac
    ;;
  pr)
    case "$ev" in
      pull_request)
        head_repo="$(jq -r '.pull_request.head.repo.full_name // empty' "$payload")"
        base_repo="$(jq -r '.pull_request.base.repo.full_name // empty' "$payload")"
        author="$(jq -r '.pull_request.user.login // empty' "$payload")"
        head_ref="$(jq -r '.pull_request.head.ref // empty' "$payload")"
        has .pull_request || deny "pull_request without a pull request payload"
        [ "$head_repo" = "$REPO" ] || deny "pull request from ${head_repo:-unknown}"
        [ "$base_repo" = "$REPO" ] || deny "pull request into ${base_repo:-unknown}"
        is_dep_bot "$author" && deny "pull request by $author"
        case "$head_ref" in dependabot/* | renovate/*) deny "branch $head_ref" ;; esac
        ;;
      push | workflow_dispatch)
        has .pull_request && deny "pull request payload"
        [ "$pref" = "$ref" ] || deny "payload ref $pref"
        case "$ref" in
          refs/heads/main) deny "main belongs to the main tier" ;;
          refs/heads/dependabot/* | refs/heads/renovate/*) deny "ref $ref" ;;
          refs/heads/*) ;;
          *) deny "ref $ref" ;;
        esac
        ;;
      *) deny "event $ev" ;;
    esac
    ;;
  *) deny "unknown tier" ;;
esac

echo "kinolune-job-guard: ok (tier $KR_TIER, $ev, $ref)"
