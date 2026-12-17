---
name: pr-review-followup
description: >
  Follow up on a GitHub PR until automated reviewers are satisfied: wait for
  review bots (Gemini Code Assist, Copilot, Codex, CodeRabbit, ...), trigger
  re-reviews after pushing fixes, judge each bot comment's validity against the
  actual code, fix what is right, ask the user about judgment calls, then reply
  to and resolve every review thread. Use this whenever a PR has just been
  created or updated in a repo that has automated reviewers, and whenever the
  user mentions review bots, waiting for PR reviews, レビュー対応,
  レビューコメント対応, or replying to / resolving PR review comments — even if
  they only say "PRを作って" and the repo is known to have review bots.
---

# PR Review Follow-up

Drive a PR through its automated-review cycle end to end: wait for bot reviews,
evaluate every comment, fix what deserves fixing, push, re-trigger, and leave
every thread answered and resolved. The goal is a PR the user can merge without
having to triage bot comments themselves.

Two entry situations, same loop:

- **Fresh PR** — most bots review automatically on open; skip triggering and go
  straight to waiting (except Copilot, see Step 0). Baseline timestamp = the
  PR's `createdAt`.
- **After pushing fixes** — bots usually do NOT re-review on push; trigger each
  one explicitly (per-bot methods in `references/reviewers.md`), capture
  `date -u +%Y-%m-%dT%H:%M:%SZ` as the new baseline *before* triggering.

## Step 0 — Identify the PR and its reviewers

```bash
gh pr view --json number,url,state,headRefName,createdAt,headRepositoryOwner
gh repo view --json nameWithOwner -q .nameWithOwner
```

Detect which bots review this repo: collect distinct bot logins from this PR's
`reviews`/`comments`, and if the PR is too fresh to have any, from the last few
merged PRs (exact commands in `references/reviewers.md`). Match them against
the known-bot table there. If an unknown review bot shows up, ask the user how
to trigger it and suggest adding it to the reference file.

Copilot code review is the exception to history-based detection: it often
leaves no trace on past PRs even where it works, and its auto-review on open
is unreliable. If the org has Copilot code review (it has reviewed any PR in
the session or the org, or the user says so), request it on every fresh PR
right after Step 0 with the API call in `references/reviewers.md`, and include
`copilot-pull-request-reviewer` in `--bots`. Confirm the request from the
issue timeline, not from the POST response.

## Step 1 — Wait for reviews (in the background)

```bash
~/.claude/skills/pr-review-followup/scripts/wait-for-reviews.sh \
  --repo OWNER/REPO --pr N \
  --bots gemini-code-assist,copilot-pull-request-reviewer \
  --since 2026-01-01T00:00:00Z --timeout 900
```

By default only submitted reviews count as a response; check
`references/reviewers.md` for per-bot wait quirks (notably: Codex's clean pass
is a plain comment, so include `--any` whenever Codex is in the expected set).

Run this with `run_in_background: true` — it sleeps between polls, and
foreground sleeps block the session. While it runs, read the PR diff so
evaluation is fast once comments land. The script exits 0 with a JSON summary
of new reviews/comments, or exits 2 on timeout naming the silent bots.

"Auto-reviews on open" is unreliable in practice — bots that reviewed the
previous PR can skip the next one without explanation. For a fresh PR, use a
short first wait (`--timeout 300`); if bots are silent after that, trigger
them explicitly rather than waiting longer.

Whenever the wait exits — success or timeout — compare who actually responded
against who you expected: `gh pr view N --json reviews`. An unexpected bot may
have reviewed (detection from history misses bots, see `references/reviewers.md`)
while an expected one stayed silent; process everything that arrived. A bot
still silent after an explicit trigger, with no error reply, is likely
uninstalled or broken: proceed without it and flag it in the final report
instead of blocking the loop on it.

## Step 2 — Collect and evaluate every comment

List unresolved threads (includes the GraphQL thread ids needed later):

```bash
~/.claude/skills/pr-review-followup/scripts/list-review-threads.sh --repo OWNER/REPO --pr N
```

Also read review bodies and standalone bot comments (`gh pr view --json
reviews,comments`) — summary-style feedback often lives there, not in threads.

Then judge each comment on its merits. This is the heart of the skill: review
bots sound confident but lack context — they misread control flow, flag
already-handled cases, and propose fixes that break invariants they can't see.
Never apply a suggestion because a bot said so; open the file, verify the claim
against what the code actually does, and check whether tests or callers already
cover the concern. Sort each comment into one of:

- **Valid** — a real bug or a clear improvement that belongs in this PR → fix it.
  Re-derive the fix yourself in context; don't paste the bot's suggestion block
  verbatim.
- **Valid but out of scope** — real, but belongs in a separate change → don't
  fix here; say so in the reply, and offer the user a follow-up issue.
- **Invalid** — the bot misread the code → reply explaining why, citing the
  actual behavior (file/line, test), and resolve.
- **Judgment call** — style tradeoffs, behavior changes, anything where
  reasonable people disagree or scope is unclear → ask the user.

Before acting on the sort, run the question-gate skill at its review
checkpoint. Give it the comments and your provisional category for each, not
your reasoning. It checks the sort against the user's own questions: is the
concern reachable in practice, does a compatibility request protect users who
do not exist yet, do the tests use real inputs. Move comments between
categories based on what it returns. Skip it only when every comment is
trivially valid or invalid (typos, formatting), and say so in the final report.

Batch the judgment calls into a single AskUserQuestion (chunk if more than 4)
instead of interrupting once per comment. Present each with the bot's claim,
your assessment, and a recommendation.

## Step 3 — Fix, verify, push

Guard before committing: `git branch --show-current` must equal the PR's
`headRefName`. This skill pushes only to the PR topic branch — never to the
default branch, whatever else the session has been doing.

Make the fixes, run the repo's test/lint commands, commit following the repo's
conventions (one commit for the round is fine; reference what it addresses),
and push. If SSH push fails (sandboxes often block the SSH agent), push over
HTTPS with gh's credentials:

```bash
git -c credential.helper='!gh auth git-credential' \
  push https://github.com/OWNER/REPO.git BRANCH
```

If push still fails (fork PR, protected branch), stop and tell the user.

## Step 4 — Reply to and resolve every thread

Every bot comment gets a reply — what was changed (with the commit SHA) or why
it was declined. Apply any comment-prefix convention from the user's or repo's
instructions (e.g. `[ClaudeCode] `). Then resolve the thread:

```bash
~/.claude/skills/pr-review-followup/scripts/reply-and-resolve.sh \
  --repo OWNER/REPO --pr N \
  --comment-id <databaseId> --thread-id <threadId> \
  --body-file /path/to/reply.md
```

Use `--body-file` for anything multi-line. Rules of engagement:

- Resolve bot threads regardless of outcome (fixed or declined) — a declined
  comment with a reasoned reply is done, not pending. Exception: if the user
  decided to leave something open, leave it open (`--no-resolve`).
- **Human** reviewer threads: reply, but never auto-resolve — resolving a
  person's thread is their call. Flag human comments to the user separately.
- Review bodies and standalone comments have no thread to resolve; cover them
  in one summary PR comment (`gh pr comment`) rather than per-item replies.

## Step 5 — Loop until quiet

After pushing fixes, re-trigger each active bot (methods in
`references/reviewers.md`), set a fresh baseline, and go back to Step 1. Stop
when a round produces no new actionable comments, or after 3 fix→re-review
rounds — at that point summarize the remaining disagreement and let the user
decide, rather than ping-ponging with a bot indefinitely.

Merging is out of scope: finish by reporting, and leave the merge to the user.

## Final report

End with a summary the user can act on without opening GitHub: what was fixed
(commits), what was declined and why, what they decided via questions, any
human comments or unresolved threads needing their attention, and the PR's
current state.

## Edge cases

- **Bot posts only an approval/LGTM with no threads** — that round is clean; done.
- **Outdated threads** (`isOutdated: true` after new pushes) — still reply and
  resolve; outdated ≠ addressed.
- **Gemini quota errors** — `/gemini review` can hit rate limits; the bot
  replies with an error comment. Report it and fall back to waiting or asking
  the user.
- **A bot re-reviews and repeats a comment you already declined** — don't
  re-litigate; reply once pointing to the earlier thread, resolve, and count it
  as non-actionable for the stop condition.
