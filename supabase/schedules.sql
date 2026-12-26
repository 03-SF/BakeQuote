-- Makes the project call its two server functions on time.
--
-- Not a migration, because it holds values that differ for every project. Run
-- it in the SQL editor after both functions are deployed (docs/go-live.md).
-- Fill in the two values first. Running it again replaces them. Never save a
-- filled-in copy in this repository.
create extension if not exists pg_cron;
create extension if not exists pg_net;

do $$
declare
  project_url text := 'PROJECT URL';  -- https://<project>.supabase.co
  job_secret  text := 'JOB SECRET';   -- the same text as the secret JOB_SECRET
begin
  if project_url !~ '^https?://[^/]+$' or length(job_secret) < 32 then
    raise exception 'Fill in the project address, without a slash at the end, and a job secret of at least 32 characters.';
  end if;
  delete from vault.secrets where name in ('bakequote_url', 'bakequote_job_secret');
  perform vault.create_secret(project_url, 'bakequote_url');
  perform vault.create_secret(job_secret, 'bakequote_job_secret');
end $$;

-- Removes the photo files of deleted accounts. Without it, deletion turns off.
select cron.schedule('remove-files', '*/10 * * * *', $$
  select net.http_post(
    url := (select decrypted_secret from vault.decrypted_secrets where name = 'bakequote_url') || '/functions/v1/remove-files',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-job-secret',
      (select decrypted_secret from vault.decrypted_secrets where name = 'bakequote_job_secret')),
    timeout_milliseconds := 60000)
$$);

-- Sends pushes. Looks every ten seconds, and calls only when one is waiting.
select cron.schedule('send-push', '10 seconds', $$
  select net.http_post(
    url := (select decrypted_secret from vault.decrypted_secrets where name = 'bakequote_url') || '/functions/v1/send-push',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-job-secret',
      (select decrypted_secret from vault.decrypted_secrets where name = 'bakequote_job_secret')),
    timeout_milliseconds := 60000)
  where exists (select 1 from public.push_outbox where next_attempt_at <= now())
$$);

-- Supabase keeps a line for every run; a week is enough.
select cron.schedule('forget-old-runs', '15 3 * * *',
  $$delete from cron.job_run_details where start_time < now() - interval '7 days'$$);
