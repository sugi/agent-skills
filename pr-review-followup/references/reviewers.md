# Known automated PR reviewers

Bot logins appear as `name[bot]` in the REST API and without the suffix in
GraphQL / `gh pr view` JSON. The scripts in this skill normalize by stripping
`[bot]`, so always pass the short form to `--bots`.

## Detecting which bots a repo uses

From the current PR (works once at least one bot has responded):

```bash
gh pr view N --json reviews,comments \
  --jq '[.reviews[].author.login, .comments[].author.login] | unique'
```

Pending review requests need GraphQL: `gh pr view --json reviewRequests` and
the REST `requested_reviewers` endpoint list users and teams only, so a pending
Copilot request never shows up there (verified 2026-11-05).

```bash
gh api graphql -f query='query { repository(owner:"OWNER", name:"REPO") {
  pullRequest(number:N) { reviewRequests(first:20) { nodes { requestedReviewer {
    __typename ... on Bot { login } ... on User { login } ... on Team { slug } } } } } } }' \
  --jq '[.data.repository.pullRequest.reviewRequests.nodes[].requestedReviewer
         | "\(.__typename):\(.login // .slug)"]'
```

If the PR is fresh (no reviews yet), look at recent merged PRs:

```bash
for n in $(gh pr list --state merged --limit 5 --json number --jq '.[].number'); do
  gh pr view "$n" --json reviews --jq '[.reviews[].author.login] | unique[]'
done | sort -u
```

Only treat logins from the table below (or ones the user confirms) as review
bots; everything else is a human.

History-based detection has a blind spot: bots that found nothing on past PRs
may have left no review at all (Codex just reacts with 👍 when clean), so they
never appear in history. Treat the detected set as a floor, not the full list —
after any wait, check the PR for reviews from bots you didn't expect.
Copilot is the worst case (see its section): request it on every fresh PR
instead of waiting to see it in history.

## Bot table

### Gemini Code Assist — `gemini-code-assist`

- **Auto-reviews on PR open**: yes (when installed).
- **Re-trigger**: comment on the PR: `gh pr comment N --body '/gemini review'`.
- **Response shape**: a review with inline comments carrying severity badges
  (critical/high/medium/low), plus a summary comment on PR open. Severity is
  the bot's opinion, not ground truth — evaluate anyway.
- **Quirks**: has a daily quota; on exhaustion it replies to the trigger
  comment with an error. Repo config lives in `.gemini/config.yaml` if present.

### GitHub Copilot code review — `copilot-pull-request-reviewer`

- **Auto-reviews on PR open**: unreliable. In one repo (2026-11-05) it
  reviewed one PR on its own, skipped another opened two minutes earlier, and
  no earlier merged PR showed a Copilot review at all. History-based detection
  therefore misses it: request it explicitly on every fresh PR (SKILL.md
  Step 0) unless it has already reviewed.
- **Request / re-trigger**: request it as a reviewer:

  ```bash
  gh api -X POST repos/OWNER/REPO/pulls/N/requested_reviewers \
    -f 'reviewers[]=copilot-pull-request-reviewer[bot]'
  ```

  Verified working (2026-07-23, 2026-11-05): the review lands in ~2 minutes.
  The POST response is not a reliable confirmation: `requested_reviewers`
  listed `"Copilot"` in 2026-07, but in 2026-11 it listed only the pending
  human reviewers although the request worked (HTTP 201). While the request is
  pending, the GraphQL query in "Detecting which bots a repo uses" shows
  `Bot:copilot-pull-request-reviewer`; after the review lands it disappears.
  Confirm from that query or from the issue timeline:

  ```bash
  gh api repos/OWNER/REPO/issues/N/timeline \
    --jq '[.[] | select(.event=="review_requested")
           | {at: .created_at, reviewer: (.requested_reviewer.login // "")}] | last'
  ```

  A `review_requested` event with `reviewer: "Copilot"` means the request went
  through. If the POST is rejected or no such event appears, ask the user to
  click "re-request review" on Copilot in the PR's Reviewers box (UI-only
  fallback).
- **Response shape**: a COMMENTED review; sometimes zero inline comments
  ("Copilot reviewed N files", or an overview body starting with
  `<!-- ccr-overview-v2 -->` that says "No open issues") — that counts as a
  clean round. Often includes
  "low confidence" suggestions; treat those with extra skepticism.

### OpenAI Codex — `chatgpt-codex-connector`

- **Auto-reviews on PR open**: depends on workspace settings.
- **Re-trigger**: comment `@codex review` (`gh pr comment N --body '@codex review'`),
  responds in ~2-3 minutes.
- **Response shape** (verified 2026-07-23): findings → a review with inline
  comments carrying P1/P2/P3 priority badges; clean pass → a plain PR *comment*
  ("Codex Review: Didn't find any major issues", naming the reviewed commit) —
  no review record at all, despite its own docs claiming a 👍 reaction. So a
  historically-clean repo shows no Codex reviews (detection blind spot above),
  and **waits that include Codex need `--any`** or the clean pass looks like a
  timeout. `--any` is safe for Codex: its only comment is the final verdict
  (the ack is a 👀 reaction, which polling never sees).

### CodeRabbit — `coderabbitai`

- **Auto-reviews on PR open**: yes (when installed).
- **Re-trigger**: comment `@coderabbitai review` (incremental) or
  `@coderabbitai full review` (from scratch).
- **Response shape**: posts a "review in progress" comment *before* the actual
  review — this is why `wait-for-reviews.sh` counts only submitted reviews, not
  comments. Can resolve its own threads when it deems them addressed.

## Adding a new bot

When a repo uses a reviewer not listed here: ask the user for its trigger
method (or find it in the bot's docs), use it for the session, and offer to
append a section to this file so the next session knows it.
