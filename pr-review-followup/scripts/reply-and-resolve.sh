#!/usr/bin/env bash
# Reply in-thread to a PR review comment, then resolve the thread.
# --comment-id is the REST databaseId of the comment being replied to;
# --thread-id is the GraphQL node id from list-review-threads.sh.
# Pass --no-resolve to reply without resolving (e.g. user chose to keep open).
set -euo pipefail

usage() {
  echo "usage: $0 --repo OWNER/REPO --pr N --comment-id ID --thread-id NODEID (--body TEXT | --body-file FILE) [--no-resolve]" >&2
  exit 1
}

REPO="" PR="" COMMENT_ID="" THREAD_ID="" BODY="" RESOLVE=1
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) REPO=$2; shift 2;;
    --pr) PR=$2; shift 2;;
    --comment-id) COMMENT_ID=$2; shift 2;;
    --thread-id) THREAD_ID=$2; shift 2;;
    --body) BODY=$2; shift 2;;
    --body-file) BODY=$(cat "$2"); shift 2;;
    --no-resolve) RESOLVE=0; shift;;
    *) usage;;
  esac
done
[ -n "$REPO" ] && [ -n "$PR" ] && [ -n "$COMMENT_ID" ] && [ -n "$BODY" ] || usage
[ "$RESOLVE" = 0 ] || [ -n "$THREAD_ID" ] || usage

gh api -X POST "repos/$REPO/pulls/$PR/comments/$COMMENT_ID/replies" \
  -f body="$BODY" --jq '"replied: " + .html_url'

if [ "$RESOLVE" = 1 ]; then
  gh api graphql -f threadId="$THREAD_ID" -f query='
mutation($threadId:ID!){
  resolveReviewThread(input:{threadId:$threadId}){ thread{ isResolved } }
}' --jq '"resolved: " + (.data.resolveReviewThread.thread.isResolved | tostring)'
fi
