# Community Bug Report — Design

## Intent
Let a player submit a plain-text bug report from the bottom of the Community page. Reports are stored privately for later review; they are not sent to the game owner as notifications.

## User experience
- Add a compact report card after the existing public player security-review section inside the Community page.
- Show a compact `گزارش باگ` toggle button. Tapping it expands a labeled multiline text box and a single `ارسال گزارش` button; tapping again closes the form. The form starts collapsed.
- Keep the form inside the existing Community page scroll area and respect the current Persian/English language setting.
- Disable repeat submission while a request is pending; show an in-game success or error status.
- Accept text only; no screenshots, files, or extra profile fields.

## Data and security
- Store reports in a new `private.mm_bug_reports` table with server-generated ID/time, authenticated `user_id`, server-derived `player_id`, and the submitted message.
- Never accept a player ID, timestamp, wallet data, or other account data from the browser as authoritative.
- The submit RPC requires a valid authenticated session, validates trimmed message length (10–1500 characters), and applies a per-account rate limit (maximum 3 reports per 10 minutes).
- Use a `SECURITY DEFINER` RPC with an empty search path, an explicit `auth.uid()` check, fully qualified object names, and execute permission only for `authenticated`; revoke `PUBLIC` and `anon`.
- Keep the table in the unexposed `private` schema with RLS enabled and no direct table grants to client roles. Players can submit but cannot read, edit, or delete reports.
- If the account has no existing player ID row, reject the submission rather than creating or changing an ID.
- Do not read or modify wallets, coins, upgrades, transfers, or other player progress.

## Review and delivery boundary
The report store can be queried later through the authorized project connection when the assistant is asked to review reports. Supabase does not push a new report into this chat automatically; no webhook, owner notification, or public issue is created.

## Approaches considered
1. **Private Supabase table + authenticated RPC (selected):** fits the game's existing `authenticatedRpc` path, keeps reports private, and avoids a new runtime.
2. **Edge Function:** adds a separately deployed endpoint without a benefit for this small text-only submission flow.
3. **GitHub issues or owner notifications:** rejected because they expose reports outside the private game database or notify the owner.

## Non-goals
No owner-facing dashboard, report replies, attachments, automatic AI diagnosis, push notification, or automatic code changes.
