# Applying this in Lovable, step by step

Paste **one step at a time** into a **new** Lovable chat. After each step, check the result yourself before moving on.

**Tip:** start each chat with the "honesty" line below. It stops the "yes I'll do that" problem.

> Before you start: tell me honestly if any part of this can't be done in this project, or needs something I have to set up myself (an API key, an extension, a dashboard setting). Don't say something is done until it actually exists in the code or database.

---

## Step 1: Database security and verification fields

> Here is a reference SQL migration: [paste the contents of `supabase/migrations/001_listings_security.sql`].
> Adapt it to my EXISTING listings table: don't create a second table. Add the missing verification columns, the admins table, the row-level-security policies, the `listings_guard` trigger, the `public_listings` view, and the `ruth_requests` / `ruth_rate_limits` tables. Show me the final SQL before applying it, and list every column name you changed.

**Check:** open the table and confirm the new columns exist. Signed out, try viewing a pending listing: it must not show.

## Step 2: Search and score

> Now apply this, adapted to my table names: [paste `002_search_and_scoring.sql`]. Then show me the result of `select name, verification_score, public.listing_score_breakdown(l) from listings l limit 5;`

**Check:** the scores are numbers between 0 and 100, and the breakdown makes sense.

## Step 3: Ruth answers only from the database

> Replace Ruth's current logic with this edge function: [paste `supabase/functions/ask-ruth/index.ts`]. Keep my existing AI provider and set LLM_BASE_URL, LLM_API_KEY and LLM_MODEL as secrets for it. Ruth must NOT answer from general knowledge. Update the Ruth UI so business cards are built from the `results` array (see this example: [paste `examples/AskRuth.tsx`]), not from Ruth's text.

**Check:** ask Ruth for something nobody is listed for. She must say nobody is listed, and must not invent a name.

## Step 4: Ongoing checks

> Add this edge function as `verify-listings`: [paste `supabase/functions/verify-listings/index.ts`]. Set secrets CRON_SECRET (a long random string) and COMPANIES_HOUSE_API_KEY. Then schedule it nightly using [paste `003_schedules.sql`]. If pg_cron/pg_net aren't available in this project, tell me, and I'll use the GitHub Actions version instead.

**Check:** the next morning, `website_checked_at` and `companies_house_checked_at` have dates in them. If they don't, it isn't running, whatever the chat says.

## Step 5: Test

Run `node scripts/test-ruth.mjs` (see the README) after editing `tests/cases.json` for your area. Every line should say PASS.
