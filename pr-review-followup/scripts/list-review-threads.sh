#!/usr/bin/env bash
# List a PR's review threads as JSON, including the GraphQL thread ids that
# resolveReviewThread needs (REST does not expose thread resolution at all).
# Default: unresolved threads only; --all includes resolved ones.
set -euo pipefail

usage() { echo "usage: $0 --repo OWNER/REPO --pr N [--all]" >&2; exit 1; }

REPO="" PR="" ALL=0
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) REPO=$2; shift 2;;
    --pr) PR=$2; shift 2;;
    --all) ALL=1; shift;;
    *) usage;;
  esac
done
[ -n "$REPO" ] && [ -n "$PR" ] || usage

gh api graphql --paginate \
  -f owner="${REPO%%/*}" -f name="${REPO##*/}" -F pr="$PR" \
  -f query='
query($owner:String!,$name:String!,$pr:Int!,$endCursor:String){
  repository(owner:$owner,name:$name){
    pullRequest(number:$pr){
      reviewThreads(first:50, after:$endCursor){
        pageInfo{hasNextPage endCursor}
        nodes{
          id isResolved isOutdated path line
          comments(first:50){
            nodes{ databaseId author{login} body createdAt url }
          }
        }
      }
    }
  }
}' | jq -s --argjson all "$ALL" '
  [.[].data.repository.pullRequest.reviewThreads.nodes[]]
  | map(select($all == 1 or .isResolved == false))
  | map({threadId: .id, isResolved, isOutdated, path, line,
         comments: [.comments.nodes[]
                    | {databaseId, author: .author.login, body, createdAt, url}]})'
