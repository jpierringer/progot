-- Clinic scorecard: turn on sending for the weekly reminder. Run after 05_account.sql. Safe to run again.
--
-- BEFORE YOU RUN THIS
-- 1. In Resend, create an API key with sending access only.
-- 2. In Supabase, open Integrations, then Vault, and add a secret named exactly:  resend_key
--    Paste the Resend key there. Don't paste it into this file or anywhere else.
-- 3. Change the two addresses below. The first must use the domain you verified in Resend.
--
-- Running this emails nobody but you. Each person still has to turn the reminder on for themselves.

create extension if not exists pg_cron;
create extension if not exists pg_net;

do $$
declare
  sender  text := 'Clinic Scorecard <CHANGE-ME@your-domain>';   -- who the email comes from
  test_to text := 'CHANGE-ME@your-email';                       -- where to send one test email
  k text;
begin
  if sender like '%CHANGE-ME%' or test_to like '%CHANGE-ME%' then raise exception 'Change the two addresses in this file first'; end if;
  select decrypted_secret into k from vault.decrypted_secrets where name = 'resend_key';
  if k is null then raise exception 'Add the Resend key to the Vault first, with the name resend_key'; end if;

  insert into clinic_private.mail (sender, app_url) values (sender, 'https://jpierringer.github.io/progot/')
    on conflict (only_row) do update set sender = excluded.sender, app_url = excluded.app_url;

  -- Every hour on Monday. The function sends only at 8 in the morning, clinic time.
  perform cron.schedule('clinic-weekly-reminder', '5 * * * 1', 'select clinic_private.send_reminders()');

  perform net.http_post(url := 'https://api.resend.com/emails',
    body := jsonb_build_object('from', sender, 'to', jsonb_build_array(test_to), 'subject', 'Clinic Scorecard test',
      'text', 'Sending works. People can now turn on the weekly reminder under Your account.'),
    headers := jsonb_build_object('Authorization', 'Bearer ' || k, 'Content-Type', 'application/json', 'User-Agent', 'clinic-scorecard'));
end $$;

select 'Done. Check your inbox for the test. If it does not arrive, run: select status_code, content from net._http_response order by id desc limit 1' as result;

-- To stop all reminders later:
--   select cron.unschedule('clinic-weekly-reminder'); delete from clinic_private.mail;
