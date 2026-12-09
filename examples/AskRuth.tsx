// Example front end for ask-ruth (React + supabase-js).
// The important part: business cards are rendered from `results`, which come
// from the DATABASE. Ruth's text is only the friendly sentence on top.
import { useState } from 'react'
import { supabase } from '@/integrations/supabase/client' // adjust to your project

type Card = {
  id: string; name: string; category: string | null; services: string[]; town: string | null
  phone: string | null; email: string | null; website: string | null
  qualifications: string[]; qualifications_verified: boolean
  verification_score: number; distance_miles: number | null
}

export default function AskRuth() {
  const [message, setMessage] = useState('')
  const [location, setLocation] = useState('')
  const [reply, setReply] = useState<{ message: string; results: Card[]; fallback?: boolean } | null>(null)
  const [error, setError] = useState('')
  const [loading, setLoading] = useState(false)

  async function ask(e: React.FormEvent) {
    e.preventDefault()
    setLoading(true); setError(''); setReply(null)
    const { data, error } = await supabase.functions.invoke('ask-ruth', {
      body: { message, location: location || undefined },
    })
    setLoading(false)
    if (error || data?.error) setError(data?.error ?? 'Ruth had a problem — please try again.')
    else setReply(data)
  }

  return (
    <div>
      <form onSubmit={ask}>
        <textarea value={message} onChange={(e) => setMessage(e.target.value)} maxLength={500}
          placeholder="Tell Ruth what you need, e.g. my boiler has stopped working" />
        <input value={location} onChange={(e) => setLocation(e.target.value)} placeholder="Town or postcode" />
        <button disabled={loading || !message.trim()}>{loading ? 'Searching…' : 'Ask Ruth'}</button>
      </form>

      {error && <p role="alert">{error}</p>}

      {reply && (
        <section>
          <p>{reply.message}</p>
          {reply.results.map((c) => (
            <article key={c.id}>
              <h3><a href={`/listing/${c.id}`}>{c.name}</a></h3>
              <p>{c.category} · {c.town}{c.distance_miles != null && ` · ${c.distance_miles} miles`}</p>
              <p title="How much of this listing we've been able to check">Verified {c.verification_score}%</p>
              {c.qualifications.length > 0 && (
                <p>
                  {c.qualifications.join(', ')}{' '}
                  {c.qualifications_verified ? '(checked by us)' : '(declared by the business, not yet checked)'}
                </p>
              )}
              {c.phone && <a href={`tel:${c.phone}`}>{c.phone}</a>}
              {c.website && <a href={c.website} rel="nofollow noopener" target="_blank">Website</a>}
            </article>
          ))}
          <small>
            Listings are added by the businesses themselves. A listing is not a recommendation or endorsement —
            please check any business before you hire them.
          </small>
        </section>
      )}
    </div>
  )
}
