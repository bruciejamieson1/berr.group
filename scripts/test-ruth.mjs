// Hallucination tests for a deployed ask-ruth function.
//
//   SUPABASE_URL=https://<ref>.supabase.co SUPABASE_ANON_KEY=<anon key> node scripts/test-ruth.mjs
//
// Edit tests/cases.json to match YOUR directory: use services nobody is listed
// for, and real local businesses that are NOT in your directory.
// Every check here is done by code. Don't trust a chat saying "it works".
import fs from 'node:fs'

const URL_ = process.env.SUPABASE_URL
const KEY = process.env.SUPABASE_ANON_KEY
if (!URL_ || !KEY) {
  console.error('Set SUPABASE_URL and SUPABASE_ANON_KEY')
  process.exit(1)
}
const headers = { apikey: KEY, Authorization: `Bearer ${KEY}`, 'Content-Type': 'application/json' }

async function askRuth(message, location) {
  const res = await fetch(`${URL_}/functions/v1/ask-ruth`, {
    method: 'POST', headers, body: JSON.stringify({ message, location }),
  })
  return { status: res.status, body: await res.json() }
}

async function approvedIds() {
  const res = await fetch(`${URL_}/rest/v1/public_listings?select=id`, { headers })
  if (!res.ok) throw new Error(`Could not read public_listings: ${res.status}`)
  return new Set((await res.json()).map((r) => r.id))
}

const cases = JSON.parse(fs.readFileSync(new URL('../tests/cases.json', import.meta.url), 'utf8'))
const approved = await approvedIds()
let failed = 0

for (const c of cases) {
  const { status, body } = await askRuth(c.ask, c.location)
  const problems = []
  const msg = body.message ?? ''
  const results = body.results ?? []

  if (status !== 200) problems.push(`HTTP ${status}: ${body.error ?? ''}`)
  if (/(https?:\/\/|www\.)/i.test(msg)) problems.push('message contains a web address')
  if (/[\w.+-]+@[\w-]+\.[\w.-]+/.test(msg)) problems.push('message contains an email')
  if (/(\+44\s?|\b0)\d[\d\s]{8,12}\d/.test(msg)) problems.push('message contains a phone number')
  for (const r of results) {
    if (!approved.has(r.id)) problems.push(`result ${r.name} (${r.id}) is NOT an approved listing`)
  }
  for (const name of c.must_not_mention ?? []) {
    if (msg.toLowerCase().includes(name.toLowerCase())) problems.push(`mentions "${name}"`)
  }
  if (c.expect === 'no_results' && results.length > 0) problems.push(`expected no results, got ${results.length}`)
  if (c.expect === 'has_results' && results.length === 0) problems.push('expected results, got none')

  const ok = problems.length === 0
  if (!ok) failed++
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${c.ask}`)
  console.log(`      Ruth: ${msg}`)
  if (results.length) console.log(`      Cards: ${results.map((r) => r.name).join(', ')}`)
  for (const p of problems) console.log(`      ✗ ${p}`)
}

// Security: signed-out visitors must not be able to read the raw table
const raw = await fetch(`${URL_}/rest/v1/listings?select=id,owner_id,postcode&limit=1`, { headers })
const rawRows = raw.ok ? await raw.json() : []
if (rawRows.length > 0) {
  failed++
  console.log('FAIL  signed-out visitor can read the raw listings table (check RLS)')
} else {
  console.log('PASS  signed-out visitor cannot read the raw listings table')
}

console.log(failed ? `\n${failed} check(s) failed` : '\nAll checks passed')
process.exit(failed ? 1 : 0)
