-- 003 — Scheduled jobs (the "ongoing" part)
--
-- This is what makes the checking ONGOING. A chat AI can't do this — it only
-- acts while it's replying to you. The database scheduler (pg_cron) runs these
-- whether or not anyone is chatting.
--
-- Needs the pg_cron and pg_net extensions (Supabase: Database → Extensions).
-- If your setup doesn't allow them, use examples/github-actions-verify-listings.yml
-- instead and skip this file.
--
-- BEFORE RUNNING, store three secrets in Supabase Vault (SQL editor):
--   select vault.create_secret('https://<project-ref>.supabase.co', 'project_url');
--   select vault.create_secret('<anon key>',                         'anon_key');
--   select vault.create_secret('<long random string>',               'cron_secret');
-- and set the same cron_secret as the CRON_SECRET secret on the
-- verify-listings edge function.

create extension if not exists pg_cron;
create extension if not exists pg_net;

-- Every night at 03:17: re-check websites + Companies House (edge function),
-- which also syncs email verification and refreshes all scores.
select cron.schedule(
  'verify-listings-nightly',
  '17 3 * * *',
  $job$
  select net.http_post(
    url     := (select decrypted_secret from vault.decrypted_secrets where name = 'project_url')
               || '/functions/v1/verify-listings',
    headers := jsonb_build_object(
      'Content-Type',  'application/json',
      'Authorization', 'Bearer ' || (select decrypted_secret from vault.decrypted_secrets where name = 'anon_key'),
      'x-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'cron_secret')
    ),
    body    := '{}'::jsonb,
    timeout_milliseconds := 120000
  );
  $job$
);

-- Every morning at 04:43: recalculate scores even if the edge function failed
-- (the 12-month "recently confirmed" points expire with time).
select cron.schedule(
  'refresh-verification-scores',
  '43 4 * * *',
  $job$ select public.refresh_verification_scores(); $job$
);

-- Every night at 02:29: privacy housekeeping.
select cron.schedule(
  'ruth-housekeeping',
  '29 2 * * *',
  $job$
  delete from public.ruth_requests    where created_at   < now() - interval '90 days';
  delete from public.ruth_rate_limits where window_start < now() - interval '1 day';
  $job$
);

-- Check they're there:   select jobname, schedule, active from cron.job;
-- See recent runs:       select * from cron.job_run_details order by start_time desc limit 20;
