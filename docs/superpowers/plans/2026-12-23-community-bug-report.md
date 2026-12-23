# Community Bug Report Implementation Plan

> **For agentic workers:** Implement each task in order and verify each task before continuing.

**Goal:** Add a private text-only bug report form at the bottom of the Community page and securely store submissions for later assistant review.

**Architecture:** Add one private database table and one authenticated, rate-limited submit RPC. Add a small form to the existing Community page that calls the existing `authenticatedRpc` helper. Reports remain unreadable to player clients and do not generate owner notifications.

**Tech Stack:** Existing single-file HTML/CSS/JavaScript app, Supabase Postgres, existing authenticated RPC transport.

**Spec:** `docs/superpowers/specs/2026-12-23-community-bug-report-design.md`

## Global Constraints
- Modify only the Community page, its translations/styles/handlers, and the new bug-report database migration.
- Never modify wallet, coin, upgrade, transfer, player-ID, or account-recovery logic.
- The client sends only the report text; server derives identity and timestamp.
- The report table stays in the private schema with RLS enabled and no client table grants.
- Only authenticated users may execute the submit RPC; revoke execution from PUBLIC and anon.
- No owner notifications, webhook, GitHub issue, or automatic chat push.
- Do not merge to main or deploy from this feature branch.

## Review Focus
- Empty, whitespace-only, too-short, and over-limit text must be rejected.
- Unauthenticated and anon callers must not be able to submit.
- Repeated concurrent requests must not bypass the per-user rate limit.
- A player must not be able to spoof another player's ID or read another report.
- Missing player-ID mapping must not create or alter an account identity.
- Submit errors or timeouts must not falsely show a success state or enable rapid duplicate clicks.

---

### Task 1: Private report storage and submit RPC

**Files:**
- Create: one new Supabase migration under `supabase/migrations/`

**Interface:**
- RPC: `public.mm_submit_bug_report(p_message text) returns jsonb`
- Success response: `{"success": true}`
- The function derives `auth.uid()`, looks up the existing player ID in `private.mm_player_ids`, validates 10–1500 trimmed characters, serializes per-user rate checks with a transaction-scoped advisory lock, and allows at most 3 reports per rolling 10 minutes.
- The private table stores `id`, `user_id`, `player_id`, `message`, and server-generated `created_at`.

- [ ] Create the migration through the Supabase CLI migration workflow.
- [ ] Enable RLS and revoke all direct client-role access to the private table.
- [ ] Create the secure RPC with empty search path and fully qualified object references.
- [ ] Revoke function execution from PUBLIC and anon; grant only authenticated.
- [ ] Verify table privileges, RLS state, function definition, and execute privileges with read-only SQL queries.
- [ ] Test valid submission, invalid lengths, missing auth, missing player ID, and rate-limit behavior in a safe test transaction/account.

### Task 2: Community page form

**Files:**
- Modify: `index.html`

**Interface:**
- Add the report card after `#mmPublicRiskButton` inside `#mmLeaderboardPage`.
- Add collapsed toggle `#mmBugReportToggle`, textarea `#mmBugReportMessage`, button `#mmBugReportSubmit`, and live status `#mmBugReportStatus`.
- Add Persian and English labels to `mmTranslations`.
- Submit through `authenticatedRpc('mm_submit_bug_report', {p_message: message})`.

- [ ] Add the compact form markup and scoped styles without changing other Community cards.
- [ ] Add Persian/English labels and placeholders.
- [ ] Add client validation, pending-button lock, and live success/error feedback.
- [ ] Verify the form stays within the Community scroll area on narrow mobile screens.
- [ ] Verify no duplicate HTML IDs and run the repository's HTML/inline-JavaScript validation plus `node --check` on extracted scripts.
- [ ] Review the final diff to confirm no unrelated or financial/account code changed.

## Delivery
Keep all work on `feature/community-bug-report`. Do not merge to `main` or trigger GitHub Pages deployment without a separate explicit request.