-- 002 — Database search (no AI) and the verification score
--
-- The score is FIXED RULES calculated by the database. No AI is involved in
-- deciding it, so it can't be "made up" and it's the same every time.

-- ── Verification score ──────────────────────────────────────────────────
-- Each rule is worth a fixed number of points; the total is out of 100.
-- Returns the breakdown so you can show businesses (and admins) exactly why
-- they got the score they did.
create or replace function public.listing_score_breakdown(l public.listings)
returns jsonb language sql stable set search_path = public as $$
  select jsonb_build_object(
    -- contact details proven to belong to the business
    'email_verified',   case when l.email_verified_at is not null then 15 else 0 end,
    'phone_verified',   case when l.phone_verified_at is not null then 15 else 0 end,
    -- it's a real business: Companies House match, or an admin checked
    -- proof of trading (sole traders aren't on Companies House)
    'business_identity', case when l.companies_house_match is true
                                or l.identity_checked_at is not null then 25 else 0 end,
    -- the website they gave actually loads (no website = no points, no penalty)
    'website_ok',       case when l.website_ok is true then 10 else 0 end,
    -- owner has confirmed their details in the last 12 months
    'recently_confirmed', case when l.owner_confirmed_at > now() - interval '12 months'
                               then 15 else 0 end,
    -- no unverified qualification claims (either none claimed, or checked)
    'qualifications',   case when cardinality(l.qualifications_declared) = 0
                                or l.qualifications_verified_at is not null then 10 else 0 end,
    -- profile is complete enough for customers to judge
    'profile_complete', case when coalesce(char_length(l.description), 0) >= 50
                                and cardinality(l.services) > 0
                                and l.town is not null then 10 else 0 end
  )
$$;

create or replace function public.listing_score(l public.listings)
returns int language sql stable set search_path = public as $$
  select coalesce(sum(value::int), 0)::int
  from jsonb_each_text(public.listing_score_breakdown(l))
$$;

-- Keep the score up to date whenever a listing changes.
-- (Runs after listings_guard because triggers fire in name order: g < s.)
create or replace function public.listings_set_score() returns trigger
language plpgsql set search_path = public as $$
begin
  new.verification_score := public.listing_score(new);
  return new;
end $$;

drop trigger if exists listings_set_score on public.listings;
create trigger listings_set_score before insert or update on public.listings
  for each row execute function public.listings_set_score();

-- Recalculate everything. The score depends on time (the 12-month
-- confirmation), so this runs daily from the scheduler (see 003).
create or replace function public.refresh_verification_scores() returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  update public.listings l
     set verification_score = public.listing_score(l)
   where verification_score is distinct from public.listing_score(l);
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function public.refresh_verification_scores() from public, anon, authenticated;
grant execute on function public.refresh_verification_scores() to service_role;

-- If the email on the listing is the same as the owner's confirmed sign-in
-- email, that email is verified.
create or replace function public.sync_email_verification() returns int
language plpgsql security definer set search_path = public, auth as $$
declare n int;
begin
  update public.listings l
     set email_verified_at = u.email_confirmed_at
    from auth.users u
   where u.id = l.owner_id
     and u.email_confirmed_at is not null
     and lower(u.email) = lower(l.email)
     and l.email_verified_at is null;
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function public.sync_email_verification() from public, anon, authenticated;
grant execute on function public.sync_email_verification() to service_role;

-- Owners press "My details are still correct" → calls this.
create or replace function public.confirm_my_listing(p_listing_id uuid) returns void
language sql security invoker set search_path = public as $$
  update public.listings set owner_confirmed_at = now()
   where id = p_listing_id and owner_id = auth.uid()
$$;
grant execute on function public.confirm_my_listing(uuid) to authenticated;

-- Score breakdown for one public listing (for a "why 70%?" tooltip).
create or replace function public.public_score_breakdown(p_listing_id uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select public.listing_score_breakdown(l) from public.listings l
   where l.id = p_listing_id and l.status = 'approved'
$$;
grant execute on function public.public_score_breakdown(uuid) to anon, authenticated;

-- ── Search: the ONLY place Ruth's businesses come from ─────────────────
-- Plain database search. Matches any of the search words (OR), ranks by text
-- relevance, then verification score, then distance. Only approved listings,
-- only public columns. Paid membership does NOT affect ranking — if you ever
-- change that, results must be labelled "Sponsored" (UK advertising rules).
create or replace function public.search_listings(
  p_query        text,
  p_lat          double precision default null,
  p_lng          double precision default null,
  p_radius_miles double precision default 25,
  p_limit        int default 10
)
returns table (
  id uuid, name text, category text, services text[], description text,
  town text, phone text, email text, website text,
  qualifications_declared text[], qualifications_verified boolean,
  verification_score int, distance_miles double precision
)
language plpgsql stable security definer set search_path = public as $$
declare
  v_tsq tsquery;
begin
  if coalesce(trim(p_query), '') = '' then
    return;
  end if;
  -- websearch_to_tsquery ANDs words; turn that into OR so "boiler repair"
  -- also finds "heating engineer — boilers".
  v_tsq := replace(websearch_to_tsquery('english', p_query)::text, ' & ', ' | ')::tsquery;
  if v_tsq::text = '' then
    return;
  end if;

  return query
  with c as (
    select l.*,
           ts_rank(l.search, v_tsq) as rnk,
           case when p_lat is null or p_lng is null or l.latitude is null then null
                else 3958.8 * 2 * asin(sqrt(
                       power(sin(radians(l.latitude - p_lat) / 2), 2) +
                       cos(radians(p_lat)) * cos(radians(l.latitude)) *
                       power(sin(radians(l.longitude - p_lng) / 2), 2)))
           end as dist
      from public.listings l
     where l.status = 'approved'
       and l.search @@ v_tsq
  )
  select c.id, c.name, c.category, c.services, c.description,
         c.town, c.phone, c.email, c.website,
         c.qualifications_declared, (c.qualifications_verified_at is not null),
         c.verification_score, round(c.dist::numeric, 1)::double precision
    from c
   where c.dist is null or c.dist <= p_radius_miles
   order by c.rnk desc, c.verification_score desc, c.dist nulls last
   limit least(greatest(coalesce(p_limit, 10), 1), 20);
end $$;

grant execute on function public.search_listings(text, double precision, double precision, double precision, int)
  to anon, authenticated;
