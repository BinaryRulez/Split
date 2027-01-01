#!/usr/bin/env bash
# What this run has to do. Usage: plan.sh <file that holds the version> <artifact>...
# A pull request builds and tests every artifact, which is kept only once its tests have passed.
# A merge publishes the version that has no release yet, with the artifacts of the pull request when it holds exactly the same files:
# nothing is built twice. When there is nothing to publish, a merge does nothing.
# Outputs: version, publish (true or false), run (the one that holds the artifacts of the pull request), todo (the artifacts to build here).
# The same file is in every BinaryRulez repository.
set -euo pipefail
file="$1"; shift
changelog="${CHANGELOG:-CHANGELOG.md}"

version="$(sed -n 's/.*<Version>\([^<]*\)<.*/\1/p' "$file" | head -1)"
[ -n "$version" ] || version="$(tr -d '[:space:]' < "$file")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "::error::No version MAJOR.MINOR.PATCH in $file"; exit 1; }
grep -qF "## [$version]" "$changelog" || { echo "::error::$changelog has no section '## [$version]'"; exit 1; }

todo="$*"; publish=false; run=
if [ "$GITHUB_REF" = refs/heads/main ] && [ "$GITHUB_EVENT_NAME" != pull_request ]; then
  if gh api "repos/$GITHUB_REPOSITORY/releases/tags/${TAG_PREFIX:-v}$version" > /dev/null 2>&1; then
    if [ "$GITHUB_EVENT_NAME" = push ]; then todo=; fi
  else
    publish=true
    head="$(gh api "repos/$GITHUB_REPOSITORY/commits/$GITHUB_SHA/pulls" --jq '.[0].head.sha // empty')"
    if [ -n "$head" ] && [ "$(gh api "repos/$GITHUB_REPOSITORY/git/commits/$head" --jq .tree.sha)" = "$(git rev-parse "$GITHUB_SHA^{tree}")" ]; then
      workflow="${GITHUB_WORKFLOW_REF%@*}"
      run="$(gh api "repos/$GITHUB_REPOSITORY/actions/workflows/${workflow##*/}/runs?head_sha=$head&event=pull_request" --jq '.workflow_runs[0].id // empty')"
    fi
    if [ -n "$run" ]; then
      kept="$(gh api "repos/$GITHUB_REPOSITORY/actions/runs/$run/artifacts" --jq '.artifacts[] | select(.expired | not) | .name')"
      todo=
      for name in "$@"; do grep -qx "$name" <<< "$kept" || todo="$todo $name"; done
    fi
  fi
fi
printf '%s\n' "version=$version" "publish=$publish" "run=$run" "todo=$todo" | tee -a "$GITHUB_OUTPUT"
