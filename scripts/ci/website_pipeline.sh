#!/usr/bin/env bash
# Trigger once. Only retry reads, since a second POST could publish twice.
set -euo pipefail

fail() { echo "::error::$1" >&2; exit 1; }
[[ ${GITLAB_PROJECT_ID:-} =~ ^[1-9][0-9]*$ ]] || fail 'Set OPSD_WEBSITE_GITLAB_PROJECT_ID'
[[ -n ${GITLAB_TRIGGER_TOKEN:-} ]] || fail 'Set OPSD_WEBSITE_GITLAB_TRIGGER_TOKEN'
[[ -n ${GITLAB_READ_TOKEN:-} ]] || fail 'Set OPSD_WEBSITE_GITLAB_READ_TOKEN'

case "${1:-}" in
  rehearse)
    [[ ${2:-} =~ ^[a-f0-9]{40}$ ]] || fail 'Expected a full CLI commit SHA'
    job=verify:release-rehearsal
    fields=(--form-string "variables[OPSD_CLI_CANDIDATE_SHA]=$2")
    ;;
  publish)
    [[ ${2:-} =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail 'Expected a stable vX.Y.Z release tag'
    job=build:release-docs
    fields=(--form-string "variables[OPSD_RELEASE_TAG]=$2"
            --form-string 'variables[OPSD_RELEASE_VENDOR]=github'
            --form-string 'variables[OPSD_RELEASE_REPOSITORY]=opsd-io/opsd-cli'
            --form-string 'variables[OPSD_RELEASE_GIT_URL]=https://github.com/opsd-io/opsd-cli.git')
    ;;
  *) fail 'Expected rehearse or publish' ;;
esac

api="https://gitlab.com/api/v4/projects/$GITLAB_PROJECT_ID"
get() {
  curl -fsS --max-time 20 --retry 3 --retry-max-time 60 \
    --header "PRIVATE-TOKEN: $GITLAB_READ_TOKEN" "$api/$1"
}

# Verify read access before starting a job that may push documentation.
get 'pipelines?per_page=1' | jq -e 'type == "array"' >/dev/null ||
  fail 'Cannot read website pipelines. Check OPSD_WEBSITE_GITLAB_READ_TOKEN and the project ID.'

pipeline=$(curl -fsS --max-time 30 --form-string "token=$GITLAB_TRIGGER_TOKEN" \
  --form-string ref=main "${fields[@]}" "$api/trigger/pipeline")
id=$(jq -er 'select(.source == "trigger" and .ref == "main") | .id' <<< "$pipeline")
sha=$(jq -er '.sha' <<< "$pipeline")
[[ $id =~ ^[1-9][0-9]*$ && $sha =~ ^[0-9a-f]{40}$ ]] || fail 'Invalid GitLab pipeline'
echo "CLI $2 · website $sha · GitLab pipeline $id · $job" | tee -a "$GITHUB_STEP_SUMMARY"

# GitLab can mark a pipeline successful even if a rule excluded the required job.
for ((attempt=1; attempt<=80; attempt++)); do
  result=$(get "pipelines/$id") || fail "Could not read GitLab pipeline $id"
  status=$(jq -er --arg sha "$sha" --argjson id "$id" \
    'select(.id == $id and .sha == $sha and .ref == "main") | .status' <<< "$result")
  case "$status" in
    success)
      jobs=$(get "pipelines/$id/jobs?per_page=100") || fail "Could not read jobs for GitLab pipeline $id"
      job_id=$(jq -er --arg name "$job" --arg sha "$sha" --argjson id "$id" '
        map(select(.name == $name)) | select(length == 1) | .[0] |
        select(.pipeline.id == $id and .commit.id == $sha and .status == "success") | .id
      ' <<< "$jobs") || fail "No successful $job for GitLab pipeline $id"
      [[ $job_id =~ ^[1-9][0-9]*$ ]] || fail 'Invalid GitLab job ID'
      echo "Verified $job (job $job_id)." | tee -a "$GITHUB_STEP_SUMMARY"
      exit 0
      ;;
    created|waiting_for_resource|preparing|pending|running|scheduled) sleep 10 ;;
    *) fail "GitLab pipeline $id did not pass ($status). Inspect $job." ;;
  esac
done
fail "Timed out waiting for $job in GitLab pipeline $id"
