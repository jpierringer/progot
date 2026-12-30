-- Clinic scorecard: each person's own settings (start page, weekly reminder) and email changes.
-- Run after 04_names.sql. Safe to run twice. This does not send any email. 06_weekly_email.sql turns that on.

begin;

do $$ begin
  if to_regclass('clinic.person_dates') is null then
    raise exception 'Run the dates update (03_dates.sql) first, then run this again';
  end if;
  if not exists (select 1 from information_schema.columns where table_schema = 'clinic' and table_name = 'members' and column_name = 'display_name') then
    raise exception 'Run the names update (04_names.sql) first, then run this again';
  end if;
end $$;

-- Only the person themselves can read or change these, so nobody can be signed up for email by someone else.
create table if not exists clinic.member_prefs (
  clinic_id uuid not null,
  user_id uuid not null,
  start_page text check (start_page ~ '^[a-z]+-[a-z]+$' and length(start_page) <= 40),
  weekly_reminder boolean not null default false,
  primary key (clinic_id, user_id),
  foreign key (clinic_id, user_id) references clinic.members on delete cascade
);
alter table clinic.member_prefs enable row level security;
revoke all on clinic.member_prefs from public, anon, authenticated;
grant select, insert, update on clinic.member_prefs to authenticated;
drop policy if exists own_prefs on clinic.member_prefs;
create policy own_prefs on clinic.member_prefs for all to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()) and clinic_private.my_role(clinic_id) is not null);

-- After someone confirms a new email, copy it to their clinic row.
create or replace function clinic.sync_my_email() returns void
language sql security definer set search_path = '' as $$
  update clinic.members m set email = lower(u.email) from auth.users u
    where u.id = auth.uid() and m.user_id = u.id and u.email is not null and m.email is distinct from lower(u.email)
$$;

alter table clinic.clinics add column if not exists timezone text not null default 'America/Chicago';

-- ---------- weekly reminder ----------
create table if not exists clinic_private.mail (
  only_row boolean primary key default true check (only_row),
  sender text not null,
  app_url text not null
);
create table if not exists clinic_private.reminders_sent (
  clinic_id uuid not null references clinic.clinics on delete cascade,
  user_id uuid not null,
  week_ending date not null,
  sent_at timestamptz not null default now(),
  primary key (clinic_id, user_id, week_ending)
);
alter table clinic_private.mail enable row level security;
alter table clinic_private.reminders_sent enable row level security;
revoke all on clinic_private.mail, clinic_private.reminders_sent from public, anon, authenticated;

-- The app only offers the reminder once sending is set up.
create or replace function clinic.reminder_ready() returns boolean
language sql stable security definer set search_path = '' as $$ select exists (select 1 from clinic_private.mail) $$;

-- What is missing for one week, in words. Dollar items are listed only for people who can see dollars.
create or replace function clinic_private.week_missing(c uuid, w date, money boolean) returns text[]
language plpgsql stable set search_path = '' as $$
declare r record; out text[] := '{}'; f text; n text[];
begin
  if not exists (select 1 from clinic.week_numbers x where x.clinic_id = c and x.week_ending = w and x.billable_hours is not null) then
    return array['Nothing has been entered yet'];
  end if;
  foreach f in array array['Billable hours', 'Cancels and no-shows', 'Booked for next week', 'Charges'] loop
    if f = 'Charges' and not money then continue; end if;
    select array_agg(p.name order by p.position, p.name) into n
      from clinic.people p
      left join clinic.week_numbers x on x.clinic_id = c and x.person_id = p.id and x.week_ending = w
      left join clinic.week_charges g on g.clinic_id = c and g.person_id = p.id and g.week_ending = w
      left join clinic.person_dates d on d.clinic_id = c and d.person_id = p.id
      where p.clinic_id = c and p.is_clinician and p.active
        and (p.expected_from is null or p.expected_from <= w) and (d.started_on is null or d.started_on <= w) and (d.ended_on is null or d.ended_on >= w - 6)
        -- people who only see a few patients a week are left out, as in the app
        and coalesce((select t.hours from clinic.person_terms t where t.clinic_id = c and t.person_id = p.id and t.hours is not null
                        and (t.starts_on is null or t.starts_on <= w) order by t.starts_on desc nulls last limit 1), 40)
          * coalesce((select t.productivity_high from clinic.person_terms t where t.clinic_id = c and t.person_id = p.id and t.productivity_high is not null
                        and (t.starts_on is null or t.starts_on <= w) order by t.starts_on desc nulls last limit 1), 1) >= 10
        and case f when 'Billable hours' then x.billable_hours is null
                   when 'Cancels and no-shows' then x.billable_hours is not null and x.cancels is null
                   when 'Booked for next week' then x.billable_hours is not null and x.booked_next_week is null
                   else x.billable_hours is not null and g.charges is null end;
    if cardinality(n) > 5 then out := out || (f || ': ' || cardinality(n) || ' clinicians');
    elsif cardinality(n) > 0 then out := out || (f || ': ' || array_to_string(n, ', ')); end if;
  end loop;
  if not exists (select 1 from clinic.weeks k where k.clinic_id = c and k.week_ending = w and k.referrals is not null) then out := out || 'Referrals'::text; end if;
  if money and not exists (select 1 from clinic.week_income k where k.clinic_id = c and k.week_ending = w and k.gross_income is not null) then out := out || 'Gross income'::text; end if;
  return out;
end $$;

create or replace function clinic_private.html(t text) returns text language sql immutable set search_path = '' as
$$ select replace(replace(replace(replace(t, '&', '&amp;'), '<', '&lt;'), '>', '&gt;'), '"', '&quot;') $$;

-- Runs every hour on Mondays. Each clinic's reminders go out at 8 in the morning its own time, or up to two hours
-- later if that run was missed. Only to people who turned it on, only if something is missing, and once a week at most.
create or replace function clinic_private.send_reminders(at timestamptz default now()) returns int
language plpgsql set search_path = '' as $$
declare s record; k text; r record; mails jsonb := '[]'; miss text[]; w date; site text;
begin
  select * into s from clinic_private.mail;
  if not found then return 0; end if;
  select decrypted_secret into k from vault.decrypted_secrets where name = 'resend_key';
  if k is null then return 0; end if;
  for r in
    select c.id as cid, c.name as clinic, m.user_id, m.role, m.display_name, u.email, (at at time zone c.timezone)::date as today
    from clinic.clinics c join clinic.members m on m.clinic_id = c.id
    join clinic.member_prefs p on p.clinic_id = c.id and p.user_id = m.user_id and p.weekly_reminder
    join auth.users u on u.id = m.user_id
    where m.role in ('owner', 'manager', 'desk') and u.email is not null
      and extract(isodow from at at time zone c.timezone) = 1 and extract(hour from at at time zone c.timezone) between 8 and 10
    order by c.id, m.user_id
  loop
    exit when jsonb_array_length(mails) >= 100;   -- the most Resend takes at once; anyone left goes in the next hour's run
    w := r.today - 2;
    if exists (select 1 from clinic_private.reminders_sent z where z.clinic_id = r.cid and z.user_id = r.user_id and z.week_ending = w) then continue; end if;
    miss := clinic_private.week_missing(r.cid, w, r.role in ('owner', 'manager'));
    if cardinality(miss) = 0 then continue; end if;
    insert into clinic_private.reminders_sent (clinic_id, user_id, week_ending) values (r.cid, r.user_id, w);
    site := to_char(w, 'FMMonth FMDD');
    mails := mails || jsonb_build_object('from', s.sender, 'to', jsonb_build_array(r.email),
      'subject', 'Numbers still needed for the week ending ' || site,
      'text', 'Hello' || coalesce(' ' || r.display_name, '') || E',\n\nSome of last week''s numbers for ' || r.clinic || ' are not in yet. The week ended Saturday, ' || site
        || E'.\n\n- ' || array_to_string(miss, E'\n- ') || E'\n\nFill them in: ' || s.app_url || E'#enter-week\n\nYou turned on this reminder. To turn it off, open Your account: ' || s.app_url || '#me-account',
      'html', '<div style="font:16px/1.5 Arial,sans-serif;color:#14211d;max-width:560px"><p>Hello' || clinic_private.html(coalesce(' ' || r.display_name, '')) || ',</p><p>Some of last week''s numbers for '
        || clinic_private.html(r.clinic) || ' are not in yet. The week ended Saturday, ' || site || '.</p><ul>'
        || (select string_agg('<li>' || clinic_private.html(x) || '</li>', '' order by o) from unnest(miss) with ordinality q(x, o))
        || '</ul><p><a href="' || s.app_url || '#enter-week" style="color:#00463c;font-weight:bold">Fill them in</a></p><p style="color:#56655f;font-size:14px">You turned on this reminder. To turn it off, open <a href="'
        || s.app_url || '#me-account" style="color:#56655f">Your account</a>.</p></div>');
  end loop;
  if jsonb_array_length(mails) > 0 then
    perform net.http_post(url := 'https://api.resend.com/emails/batch', body := mails,
      headers := jsonb_build_object('Authorization', 'Bearer ' || k, 'Content-Type', 'application/json', 'User-Agent', 'clinic-scorecard'));
  end if;
  return jsonb_array_length(mails);
end $$;

revoke all on function clinic.sync_my_email(), clinic.reminder_ready(), clinic_private.week_missing(uuid, date, boolean),
  clinic_private.html(text), clinic_private.send_reminders(timestamptz) from public, anon, authenticated;
grant execute on function clinic.sync_my_email(), clinic.reminder_ready() to authenticated;

commit;

notify pgrst, 'reload schema';

select 'Done. Start pages and email changes work now. Run 06_weekly_email.sql to turn on the weekly reminder' as result;
