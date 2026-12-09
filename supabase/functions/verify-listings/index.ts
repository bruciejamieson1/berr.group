// verify-listings — the ONGOING checking job. No AI anywhere in here.
//
// Called every night by the scheduler (supabase/migrations/003_schedules.sql,
// or the GitHub Actions example). Each run:
//   1. checks listed websites actually load
//   2. checks Companies House numbers exist, are active and match the name
//   3. marks emails verified when they match the owner's confirmed sign-in email
//   4. recalculates every verification score
// The score itself is fixed rules in the database (listing_score_breakdown).
//
// Secrets:
//   CRON_SECRET             long random string; the scheduler must send it
//   COMPANIES_HOUSE_API_KEY from developer.company-information.service.gov.uk
// SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are provided automatically.

import { createClient } from 'npm:@supabase/supabase-js@2'

const db = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, {
  auth: { persistSession: false },
})
const CRON_SECRET = Deno.env.get('CRON_SECRET') ?? ''
const CH_KEY = Deno.env.get('COMPANIES_HOUSE_API_KEY') ?? ''
const BATCH = 50
const WEBSITE_RECHECK_DAYS = 7
const CH_RECHECK_DAYS = 30

const daysAgo = (d: number) => new Date(Date.now() - d * 86_400_000).toISOString()

function timingSafeEqual(a: string, b: string) {
  if (a.length !== b.length) return false
  let diff = 0
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i)
  return diff === 0
}

// Only fetch normal public web addresses (stops someone listing
// "http://localhost/..." to make our server poke at internal things).
function safePublicUrl(raw: string): URL | null {
  try {
    const u = new URL(/^https?:\/\//i.test(raw) ? raw : `https://${raw}`)
    if (!['http:', 'https:'].includes(u.protocol)) return null
    const h = u.hostname.toLowerCase()
    if (h === 'localhost' || h.endsWith('.local') || h.endsWith('.internal')) return null
    if (/^\d+\.\d+\.\d+\.\d+$/.test(h) || h.includes(':')) return null // raw IPs
    if (!h.includes('.')) return null
    return u
  } catch {
    return null
  }
}

async function websiteLoads(raw: string): Promise<boolean> {
  const url = safePublicUrl(raw)
  if (!url) return false
  try {
    const res = await fetch(url, {
      redirect: 'follow',
      signal: AbortSignal.timeout(10_000),
      headers: { 'User-Agent': 'DirectoryListingCheck/1.0' },
    })
    await res.body?.cancel()
    return res.status < 400
  } catch {
    return false
  }
}

// "ACME Plumbing & Heating Ltd." → "acme plumbing and heating"
const normaliseName = (s: string) =>
  s.toLowerCase()
    .replace(/&/g, ' and ')
    .replace(/\b(ltd|limited|llp|plc|the)\b/g, ' ')
    .replace(/[^a-z0-9]+/g, ' ')
    .trim()

async function companiesHouse(number: string, listingName: string) {
  const num = number.replace(/\s+/g, '').toUpperCase()
  if (!/^[A-Z0-9]{8}$/.test(num)) return { match: false, chName: null as string | null }
  const res = await fetch(`https://api.company-information.service.gov.uk/company/${num}`, {
    headers: { Authorization: `Basic ${btoa(`${CH_KEY}:`)}` },
    signal: AbortSignal.timeout(10_000),
  })
  if (res.status === 404) return { match: false, chName: null }
  if (!res.ok) throw new Error(`Companies House ${res.status}`) // try again next run
  const c = await res.json()
  const active = c.company_status === 'active'
  const sameName = normaliseName(c.company_name ?? '') === normaliseName(listingName)
  // Not matching isn't proof of fraud (trading names differ) — it just
  // doesn't earn the points. An admin can review companies_house_name.
  return { match: active && sameName, chName: (c.company_name as string) ?? null }
}

Deno.serve(async (req) => {
  const given = req.headers.get('x-cron-secret') ?? ''
  if (!CRON_SECRET || !timingSafeEqual(given, CRON_SECRET)) {
    return new Response('Forbidden', { status: 403 })
  }

  const summary = { websites_checked: 0, companies_checked: 0, emails_verified: 0, scores_changed: 0, errors: 0 }

  // 1. Websites not checked in the last week
  const { data: sites, error: e1 } = await db
    .from('listings')
    .select('id, website')
    .in('status', ['pending', 'approved'])
    .not('website', 'is', null)
    .or(`website_checked_at.is.null,website_checked_at.lt.${daysAgo(WEBSITE_RECHECK_DAYS)}`)
    .limit(BATCH)
  if (e1) console.error(e1.message)
  for (const l of sites ?? []) {
    const ok = await websiteLoads(l.website)
    const { error } = await db.from('listings')
      .update({ website_ok: ok, website_checked_at: new Date().toISOString() })
      .eq('id', l.id)
    if (error) { summary.errors++; console.error(error.message) } else summary.websites_checked++
  }

  // 2. Companies House numbers not checked in the last month
  if (CH_KEY) {
    const { data: cos, error: e2 } = await db
      .from('listings')
      .select('id, name, company_number')
      .in('status', ['pending', 'approved'])
      .not('company_number', 'is', null)
      .or(`companies_house_checked_at.is.null,companies_house_checked_at.lt.${daysAgo(CH_RECHECK_DAYS)}`)
      .limit(BATCH)
    if (e2) console.error(e2.message)
    for (const l of cos ?? []) {
      try {
        const r = await companiesHouse(l.company_number, l.name)
        const { error } = await db.from('listings').update({
          companies_house_match: r.match,
          companies_house_name: r.chName,
          companies_house_checked_at: new Date().toISOString(),
        }).eq('id', l.id)
        if (error) throw new Error(error.message)
        summary.companies_checked++
      } catch (err) {
        summary.errors++
        console.error('companies house check failed for', l.id, err)
      }
      await new Promise((r) => setTimeout(r, 600)) // stay well under CH's rate limit
    }
  } else {
    console.warn('COMPANIES_HOUSE_API_KEY not set — skipping Companies House checks')
  }

  // 3 + 4. Email verification and scores (database functions)
  const { data: emails, error: e3 } = await db.rpc('sync_email_verification')
  if (e3) { summary.errors++; console.error(e3.message) } else summary.emails_verified = emails ?? 0
  const { data: scores, error: e4 } = await db.rpc('refresh_verification_scores')
  if (e4) { summary.errors++; console.error(e4.message) } else summary.scores_changed = scores ?? 0

  console.log(JSON.stringify(summary))
  return new Response(JSON.stringify(summary), {
    status: summary.errors ? 207 : 200,
    headers: { 'Content-Type': 'application/json' },
  })
})
