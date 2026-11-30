-- One-time update, 30 November 2026. Paste into Supabase, SQL Editor, and click Run. Safe to run more than once.
-- The auction and the "notify me" sign-up are hidden on the site, but the database still accepted bids and
-- sign-ups from anyone who called it directly. This closes both. Orders and order lookups are not affected.
revoke execute on function place_bid(text, text, text, text, integer) from public, anon, authenticated;
revoke execute on function join_waitlist(text, text) from public, anon, authenticated;
