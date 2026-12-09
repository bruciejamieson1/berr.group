# Grounded AI directory search: an AI assistant that can't make businesses up

A reference implementation for a local business directory with an AI assistant ("Ruth") on **Supabase** (which is also what Lovable Cloud runs on). It solves two problems:

1. **Hallucinations.** The assistant recommends businesses that don't exist, or that aren't in the directory.
2. **"Ongoing" checks that never happen.** You ask a chat AI to keep checking listings and scoring them. It says it will, but it can't.

## Why the AI kept saying it would do things it couldn't

A chat AI only does anything **while it's replying to you**. It has no background process, no timer and no memory once the chat is closed. Asked to "keep checking every listing and give it a %", it can't. It can only **write the code** that does that. It's also trained to be agreeable, so it says "yes, I'll do that" rather than "I can't, that needs building". Pressure makes this worse: it promises harder.

> **The AI is brilliant at writing the code. It just can't *be* the code.**

So this repo moves every job to the right place:

| Job | Who does it | Why |
|---|---|---|
| Understand what the customer wants | AI | Good with messy language |
| Find matching businesses | **Database search** | Can only return real, approved rows |
| Write the friendly reply | AI, given **only** those rows | Nothing else to talk about |
| Check the reply | **Code** | Drops anything that wasn't in the rows |
| Contact details on screen | **Database** | AI never writes phone numbers or links |
| Ongoing checks (websites, Companies House) | **Scheduled job** | Runs every night with nobody chatting |
| Verification % | **Fixed rules in the database** | Same answer every time, can't be invented |

## How a request flows

```
Customer: "my boiler's packed in, I'm in Bathgate"
   │
   ▼
1. AI → {"search_terms": "boiler repair heating engineer", "location": "Bathgate"}
        (told never to name businesses)
   │
   ▼
2. DATABASE search_listings()  — approved listings only, within 25 miles
   │
   ├── 0 rows → "Nobody is listed for that near Bathgate yet."   (AI not asked)
   │
   ▼
3. AI writes 1–3 sentences using ONLY those rows
   │
   ▼
4. CODE checks: ids all from step 2? no phone/email/URL? no unknown "… Ltd"?
   │
   ├── fails → plain list of the real matches instead
   │
   ▼
5. Screen shows business cards built from DATABASE rows
```

## What's in here

| File | What it does |
|---|---|
| `supabase/migrations/001_listings_security.sql` | Listings table, admins, **row-level security**, owner can't approve or verify themselves, public view without private fields, request log and rate limits |
| `supabase/migrations/002_search_and_scoring.sql` | Database search (no AI) and the **verification score** (fixed rules, out of 100) |
| `supabase/migrations/003_schedules.sql` | Nightly jobs that make the checking ongoing (pg_cron) |
| `supabase/functions/ask-ruth/` | The assistant: search first, AI second, code checks last |
| `supabase/functions/verify-listings/` | Nightly checker: websites, Companies House, email, scores. **No AI.** |
| `scripts/test-ruth.mjs` + `tests/cases.json` | Automatic hallucination and security tests |
| `examples/AskRuth.tsx` | Front-end example: cards come from the database, not from AI text |
| `examples/github-actions-verify-listings.yml` | Nightly scheduler if you can't use pg_cron |
| `LOVABLE_PROMPT.md` | Prompts to paste into Lovable to apply this to an existing project |

## The verification score (out of 100)

| Rule | Points |
|---|---|
| Listing email matches the owner's confirmed sign-in email | 15 |
| Phone number verified | 15 |
| Companies House: active and name matches, **or** an admin checked proof of trading (sole traders) | 25 |
| Website loads | 10 |
| Owner confirmed their details in the last 12 months | 15 |
| No unverified qualification claims (none claimed, or checked against the register) | 10 |
| Profile complete (description, services, town) | 10 |

Change the points in `listing_score_breakdown()` to suit. `public_score_breakdown(id)` returns the breakdown so you can show a business why it got its score. Owners **cannot** set any of these fields themselves; a database trigger blocks it.

Phone verification needs an SMS code (e.g. Twilio Verify) or an admin call. Until you have one, an admin sets `phone_verified_at` by hand.

## Setup

### Option A: you have the Supabase dashboard / CLI
1. Read `001_listings_security.sql`. **If you already have a listings table, adapt it first** (add the verification columns to your table instead of creating a new one).
2. Run `001`, then `002`, in the SQL editor.
3. Make yourself an admin: `insert into public.admins (user_id) values ('<your auth user id>');`
4. Deploy the functions: `supabase functions deploy ask-ruth` and `supabase functions deploy verify-listings`.
5. Set the function secrets (listed at the top of each `index.ts`).
6. Schedule: run `003_schedules.sql` (after creating the Vault secrets it lists), or use the GitHub Actions example.
7. Edit `tests/cases.json` for your area and run `node scripts/test-ruth.mjs`.

### Option B: Lovable
See [`LOVABLE_PROMPT.md`](LOVABLE_PROMPT.md). Do it in steps, and after each step **check for yourself** (look at the table, run the tests). Don't take the chat's word that it's done.

## AI provider

`ask-ruth` talks to any **OpenAI-compatible** chat endpoint (`LLM_BASE_URL`, `LLM_API_KEY`, `LLM_MODEL`). Most AI gateways, including the one built into Lovable, offer this. Check your provider's docs for the exact base URL and model names. Set a **monthly spend limit** on the AI account.

## Security checklist

- [ ] Signed out, `GET /rest/v1/listings` returns nothing (the test script checks this)
- [ ] Signed out, `public_listings` shows only approved listings, with no postcode/owner/email-verification internals
- [ ] An owner can't edit someone else's listing, or set their own `status` / `*_verified_at` / score
- [ ] Owner edits to an approved listing send it back to `pending` for review
- [ ] Service-role key, AI key and Companies House key are server secrets only, never in browser code
- [ ] Run your platform's security scanner (Lovable has one) and fix what it flags

## Not covered here (but needed before launch)

- **Legal pages**: privacy policy, terms and cookie notice must be final, not drafts.
- **"Found online" results** (businesses not in the directory): if you add them, use a real places API (e.g. Google Places, OpenStreetMap). **Never** let the AI "search the web" itself. Label them clearly as *not listed and not checked*, and follow the provider's display and caching terms.
- **Paid placement**: if paying members ever rank higher, label them "Sponsored". `search_listings` deliberately ignores payment.
- **Reviews**: UK law (DMCC Act 2024) requires steps to stop fake reviews.
- **Backups**: check your plan actually includes them.

## Status

This is a reference design, not a drop-in product. The SQL has been run against Postgres in a local test harness. The edge functions have not been deployed against a live project. Adapt table and column names to yours, and run the tests before going live.

## Licence

MIT. See `LICENSE`.
