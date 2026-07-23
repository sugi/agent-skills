#!/usr/bin/env bash
# Poll a PR until every expected review bot has submitted a review newer than
# the baseline timestamp. Run in the background (it sleeps between polls).
#
# Only submitted reviews count as completion by default — several bots post
# "review in progress" comments first, which would be false positives. Pass
# --any to also accept plain comments (for bots that reply without a review).
#
# Exit codes: 0 = all bots responded (JSON summary on stdout),
#             2 = timeout (silent bots listed on stderr), 1 = usage error.
set -euo pipefail

usage() {
  echo "usage: $0 --repo OWNER/REPO --pr N --bots a,b,c --since ISO8601 [--timeout 900] [--interval 60] [--any]" >&2
  exit 1
}

REPO="" PR="" BOTS="" SINCE="" TIMEOUT=900 INTERVAL=60 ANY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) REPO=$2; shift 2;;
    --pr) PR=$2; shift 2;;
    --bots) BOTS=$2; shift 2;;
    --since) SINCE=$2; shift 2;;
    --timeout) TIMEOUT=$2; shift 2;;
    --interval) INTERVAL=$2; shift 2;;
    --any) ANY=1; shift;;
    *) usage;;
  esac
done
[ -n "$REPO" ] && [ -n "$PR" ] && [ -n "$BOTS" ] && [ -n "$SINCE" ] || usage

deadline=$(( $(date +%s) + TIMEOUT ))
pending="$BOTS"
while :; do
  data=$(gh pr view "$PR" --repo "$REPO" --json reviews,comments)
  pending=$(jq -r --arg since "$SINCE" --arg bots "$BOTS" --argjson any "$ANY" '
    ($bots | split(",")) as $expected
    | ((if $any == 1 then [.reviews[], .comments[]] else .reviews end)
       | map(select((.submittedAt // .createdAt) > $since)
             | .author.login | sub("\\[bot\\]$"; ""))
       | unique) as $responded
    | ($expected - $responded) | join(",")
  ' <<<"$data")
  if [ -z "$pending" ]; then
    jq --arg since "$SINCE" \
      '{reviews:  [.reviews[]  | select(.submittedAt > $since)],
        comments: [.comments[] | select(.createdAt  > $since)]}' <<<"$data"
    exit 0
  fi
  if [ "$(date +%s)" -ge "$deadline" ]; then
    echo "timeout after ${TIMEOUT}s: still waiting for: $pending" >&2
    exit 2
  fi
  sleep "$INTERVAL"
done
