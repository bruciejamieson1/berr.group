-- 001 — Listings table, admin role, and row-level security
--
-- ADAPT BEFORE RUNNING: if you already have a listings table, don't run the
-- CREATE TABLE. Instead add the missing columns (the "verification evidence"
-- block) to your table and rename things below to match yours.
--
-- Security model:
--   * The public (signed out) can NOT read the listings table at all.
--     They read the public_listings view, which only shows APPROVED listings
--     and only the columns that are meant to be public.
--   * A business owner can read/create/edit/delete ONLY their own listing,
--     and can never approve it or mark it as verified (a trigger enforces this).
--   * Admins (rows in public.admins) can do everything.
--   * Server code using the service-role key (the verify-listings job) is
--     trusted. Never put that key in the browser.


-- ── Admins ──────────────────────────────────────────────────────────────
create table if not exists public.admins (
  user_id uuid primary key references auth.users(id) on delete cascade
);
alter table public.admins enable row level security;
-- No policies: nobody can read/write this table through the API.
-- Add an admin by running in the SQL editor:
--   insert into public.admins (user_id) values ('<auth user id>');

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.admins where user_id = auth.uid())
$$;

-- True for admins and for anything that isn't a normal signed-in/out API user
-- (service role, SQL editor, scheduled jobs).
create or replace function public.is_trusted_caller() returns boolean
language sql stable set search_path = public as $$
  select current_user not in ('anon', 'authenticated') or public.is_admin()
$$;

-- ── Listings ────────────────────────────────────────────────────────────
do $$ begin
  create type public.listing_status as enum ('pending', 'approved', 'rejected');
exception when duplicate_object then null; end $$;

-- array_to_string isn't marked immutable, which generated columns require.
create or replace function public.immutable_array_to_string(text[], text)
returns text language sql immutable parallel safe as $$ select array_to_string($1, $2) $$;

create table if not exists public.listings (
  id                uuid primary key default gen_random_uuid(),
  owner_id          uuid not null references auth.users(id) on delete cascade,
  name              text not null check (char_length(name) between 2 and 120),
  category          text,
  services          text[] not null default '{}',
  description       text check (char_length(description) <= 2000),
  town              text,
  postcode          text,               -- private: used for distance only, never shown
  latitude          double precision,   -- private: filled from postcode
  longitude         double precision,
  phone             text,
  email             text,
  website           text,
  company_number    text,               -- Companies House number, if a limited company
  qualifications_declared text[] not null default '{}',  -- e.g. {'Gas Safe'}
  status            public.listing_status not null default 'pending',

  -- verification evidence: set by admins or the verify-listings job, NEVER by owners
  email_verified_at          timestamptz,
  phone_verified_at          timestamptz,
  identity_checked_at        timestamptz,  -- admin saw proof of trading (for sole traders)
  companies_house_checked_at timestamptz,
  companies_house_match      boolean,
  companies_house_name       text,         -- what Companies House says, for admin review
  website_checked_at         timestamptz,
  website_ok                 boolean,
  qualifications_verified_at timestamptz,  -- admin checked them against the official register
  owner_confirmed_at         timestamptz,  -- owner last confirmed "my details are correct"
  verification_score         int not null default 0,

  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),

  search tsvector generated always as (
    setweight(to_tsvector('english', coalesce(name, '')), 'A') ||
    setweight(to_tsvector('english', coalesce(category, '') || ' ' ||
              public.immutable_array_to_string(services, ' ')), 'A') ||
    setweight(to_tsvector('english', coalesce(description, '')), 'B') ||
    setweight(to_tsvector('english', coalesce(town, '')), 'C')
  ) stored
);

create index if not exists listings_search_idx on public.listings using gin (search);
create index if not exists listings_status_idx on public.listings (status);
create index if not exists listings_owner_idx  on public.listings (owner_id);

alter table public.listings enable row level security;

drop policy if exists listings_owner_select on public.listings;
create policy listings_owner_select on public.listings
  for select to authenticated using (owner_id = auth.uid() or public.is_admin());

drop policy if exists listings_owner_insert on public.listings;
create policy listings_owner_insert on public.listings
  for insert to authenticated with check (owner_id = auth.uid() or public.is_admin());

drop policy if exists listings_owner_update on public.listings;
create policy listings_owner_update on public.listings
  for update to authenticated
  using (owner_id = auth.uid() or public.is_admin())
  with check (owner_id = auth.uid() or public.is_admin());

drop policy if exists listings_owner_delete on public.listings;
create policy listings_owner_delete on public.listings
  for delete to authenticated using (owner_id = auth.uid() or public.is_admin());

-- No policy for anon: signed-out visitors cannot touch the table directly.

-- ── Guard trigger: owners can't approve or verify themselves ───────────
create or replace function public.listings_guard() returns trigger
language plpgsql set search_path = public as $$
begin
  if not public.is_trusted_caller() then
    if tg_op = 'INSERT' then
      new.owner_id := auth.uid();
      new.status := 'pending';
      new.email_verified_at := null;  new.phone_verified_at := null;
      new.identity_checked_at := null;
      new.companies_house_checked_at := null; new.companies_house_match := null;
      new.companies_house_name := null;
      new.website_checked_at := null; new.website_ok := null;
      new.qualifications_verified_at := null;
      new.owner_confirmed_at := now();
    else
      -- owners can't change these at all
      new.owner_id := old.owner_id;
      new.status := old.status;
      new.email_verified_at := old.email_verified_at;
      new.phone_verified_at := old.phone_verified_at;
      new.identity_checked_at := old.identity_checked_at;
      new.companies_house_checked_at := old.companies_house_checked_at;
      new.companies_house_match := old.companies_house_match;
      new.companies_house_name := old.companies_house_name;
      new.website_checked_at := old.website_checked_at;
      new.website_ok := old.website_ok;
      new.qualifications_verified_at := old.qualifications_verified_at;
      -- an owner can only "touch" their confirmation date, and only to now()
      if new.owner_confirmed_at is distinct from old.owner_confirmed_at then
        new.owner_confirmed_at := now();
      end if;
      -- if an owner changes what the public sees, it goes back for review
      if (new.name, new.category, new.services, new.description, new.town,
          new.phone, new.email, new.website, new.company_number,
          new.qualifications_declared)
         is distinct from
         (old.name, old.category, old.services, old.description, old.town,
          old.phone, old.email, old.website, old.company_number,
          old.qualifications_declared)
         and old.status = 'approved' then
        new.status := 'pending';
      end if;
    end if;
  end if;

  if tg_op = 'UPDATE' then
    -- changing a fact throws away the evidence for the old fact (for everyone)
    if new.email is distinct from old.email
       and new.email_verified_at is not distinct from old.email_verified_at then
      new.email_verified_at := null;
    end if;
    if new.phone is distinct from old.phone
       and new.phone_verified_at is not distinct from old.phone_verified_at then
      new.phone_verified_at := null;
    end if;
    if new.website is distinct from old.website
       and new.website_ok is not distinct from old.website_ok then
      new.website_ok := null; new.website_checked_at := null;
    end if;
    if (new.company_number is distinct from old.company_number or new.name is distinct from old.name)
       and new.companies_house_match is not distinct from old.companies_house_match then
      new.companies_house_match := null; new.companies_house_checked_at := null;
      new.companies_house_name := null;
    end if;
    if new.qualifications_declared is distinct from old.qualifications_declared
       and new.qualifications_verified_at is not distinct from old.qualifications_verified_at then
      new.qualifications_verified_at := null;
    end if;
  end if;

  new.updated_at := now();
  return new;
end $$;

drop trigger if exists listings_guard on public.listings;
create trigger listings_guard before insert or update on public.listings
  for each row execute function public.listings_guard();

-- ── What the public may see ─────────────────────────────────────────────
-- Runs with the view owner's rights (bypasses RLS on purpose) but can only
-- ever return approved rows and these columns. No postcode, no coordinates,
-- no owner id, no verification internals beyond the score.
create or replace view public.public_listings
with (security_invoker = false) as
select id, name, category, services, description, town,
       phone, email, website,
       qualifications_declared,
       (qualifications_verified_at is not null) as qualifications_verified,
       verification_score, updated_at
from public.listings
where status = 'approved';

revoke all on public.public_listings from public;
grant select on public.public_listings to anon, authenticated;

-- ── Request log + rate limiting for Ruth (server-only tables) ──────────
-- Deliberately does NOT store the customer's message text — only the
-- search terms the AI extracted and which listings were shown.
create table if not exists public.ruth_requests (
  id              bigint generated always as identity primary key,
  created_at      timestamptz not null default now(),
  search_terms    jsonb,
  candidate_ids   uuid[] not null default '{}',
  recommended_ids uuid[] not null default '{}',
  outcome         text not null  -- answered | no_matches | fallback | off_topic | rate_limited | error
);
alter table public.ruth_requests enable row level security;  -- no policies = server only

create table if not exists public.ruth_rate_limits (
  key          text primary key,
  window_start timestamptz not null,
  hits         int not null
);
alter table public.ruth_rate_limits enable row level security;

create or replace function public.ruth_rate_limit_hit(p_key text, p_max int, p_window_seconds int)
returns boolean language plpgsql security definer set search_path = public as $$
declare v_hits int;
begin
  insert into ruth_rate_limits as r (key, window_start, hits)
  values (p_key, now(), 1)
  on conflict (key) do update set
    hits = case when r.window_start < now() - make_interval(secs => p_window_seconds)
                then 1 else r.hits + 1 end,
    window_start = case when r.window_start < now() - make_interval(secs => p_window_seconds)
                then now() else r.window_start end
  returning hits into v_hits;
  return v_hits <= p_max;
end $$;

revoke execute on function public.ruth_rate_limit_hit(text, int, int) from public, anon, authenticated;
grant execute on function public.ruth_rate_limit_hit(text, int, int) to service_role;
