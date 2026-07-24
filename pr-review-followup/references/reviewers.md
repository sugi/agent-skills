# Known automated PR reviewers

Bot logins appear as `name[bot]` in the REST API and without the suffix in
GraphQL / `gh pr view` JSON. The scripts in this skill normalize by stripping
`[bot]`, so always pass the short form to `--bots`.

## Detecting which bots a repo uses

From the current PR (works once at least one bot has responded):

```bash
gh pr view N --json reviews,comments,reviewRequests \
  --jq '{reviewed: ([.reviews[].author.login, .comments[].author.login] | unique),
         requested: [.reviewRequests[].login? // .reviewRequests[].name?]}'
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

- **Auto-reviews on PR open**: only if the repo/org has automatic review
  enabled; otherwise it reviews when requested. The auto request is a plain
  `review_requested` timeline event attributed to the *PR author*, fired ~1s
  after the PR opens — actor can't distinguish auto from manual, only a
  timestamp ≈ the PR's `createdAt` can.
- **Check before every trigger** — requesting while a request is pending or
  right after a finished review queues a duplicate full review even with no
  new commits (observed 2026-07-24, booster-edge-dual-router#210):

  ```bash
  # Pending request? "Copilot" listed => already queued, do not request again
  gh api repos/OWNER/REPO/pulls/N --jq '[.requested_reviewers[].login]'
  # Trigger history: every review_requested event with timestamp
  gh api repos/OWNER/REPO/issues/N/timeline --paginate \
    --jq '.[] | select(.event == "review_requested")
          | {reviewer: .requested_reviewer.login, at: .created_at}'
  # Submitted reviews (compare against your baseline)
  gh api repos/OWNER/REPO/pulls/N/reviews \
    --jq '.[] | {user: .user.login, at: .submitted_at}'
  ```

  Copilot drops out of `requested_reviewers` once its review is submitted:
  listed = review in flight; not listed but a
  `copilot-pull-request-reviewer[bot]` review newer than your baseline =
  this round is already done.
- **Re-trigger**: re-request it as a reviewer:

  ```bash
  gh api -X POST repos/OWNER/REPO/pulls/N/requested_reviewers \
    -f 'reviewers[]=copilot-pull-request-reviewer[bot]'
  ```

  Verified working (2026-07-23): the response lists `"Copilot"` in
  `requested_reviewers` and the review lands in ~2 minutes. If the call is
  rejected, ask the user to click "re-request review" on Copilot in the PR's
  Reviewers box (UI-only fallback).
- **Response shape**: a COMMENTED review; sometimes zero inline comments
  ("Copilot reviewed N files") — that counts as a clean round. Often includes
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
