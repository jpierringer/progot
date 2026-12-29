-- Clinic scorecard: database setup.
-- Run once in the Supabase SQL editor. It all succeeds or nothing is changed.
--
-- Who can do what
--   owner      everything, including pay, expenses, plans, users and the change log
--   office     enters and sees weekly numbers, monthly billing and referrals. No pay, expenses or plans
--   clinician  sees their own targets and weekly numbers only, and changes nothing
-- Nobody can see anything without signing in and using an invite.
-- Store totals only. Never put patient names or details in here.

begin;

create schema clinic;
create schema clinic_private;   -- helpers, never exposed through the API

-- ---------- tables ----------
create table clinic.clinics (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(name) between 1 and 120),
  created_at timestamptz not null default now()
);

create table clinic.people (
  clinic_id uuid not null references clinic.clinics on delete cascade,
  id text not null check (length(id) between 1 and 40),
  name text not null check (length(name) <= 120),
  is_clinician boolean not null default true,
  active boolean not null default true,
  position int not null default 0,
  goal_new_patients numeric check (goal_new_patients >= 0),
  goal_booked numeric check (goal_booked >= 0),
  goal_booked_low numeric check (goal_booked_low >= 0),
  goal_arrival numeric check (goal_arrival between 0 and 100),
  goal_arrival_low numeric check (goal_arrival_low between 0 and 100),
  goal_avg_charge numeric check (goal_avg_charge >= 0),
  goal_avg_charge_low numeric check (goal_avg_charge_low >= 0),
  primary key (clinic_id, id)
);

-- Role, hours and productivity over time. No start date means "from the beginning". Empty means unchanged.
create table clinic.person_terms (
  clinic_id uuid not null,
  person_id text not null,
  id text not null check (length(id) between 1 and 40),
  starts_on date,
  reason text check (length(reason) <= 120),
  role text check (length(role) <= 40),
  hours numeric check (hours between 0 and 168),
  productivity_low numeric check (productivity_low between 0 and 1),
  productivity_high numeric check (productivity_high between 0 and 1),
  primary key (clinic_id, person_id, id),
  foreign key (clinic_id, person_id) references clinic.people on delete cascade
);
create unique index person_terms_one_start on clinic.person_terms (clinic_id, person_id) where starts_on is null;

-- Pay over time, kept apart so only owners can read it.
create table clinic.person_pay (
  clinic_id uuid not null,
  person_id text not null,
  id text not null check (length(id) between 1 and 40),
  starts_on date,
  reason text check (length(reason) <= 120),
  pay_type text check (pay_type in ('salary', 'work', 'hour')),
  rate numeric check (rate >= 0),
  overhead_percent numeric check (overhead_percent between 0 and 90),
  primary key (clinic_id, person_id, id),
  foreign key (clinic_id, person_id) references clinic.people on delete cascade
);
create unique index person_pay_one_start on clinic.person_pay (clinic_id, person_id) where starts_on is null;

create table clinic.weeks (
  clinic_id uuid not null references clinic.clinics on delete cascade,
  week_ending date not null check (extract(isodow from week_ending) = 6),   -- weeks end on Saturday
  gross_income numeric check (gross_income >= 0),
  referrals numeric check (referrals >= 0),
  note text check (length(note) <= 300),
  primary key (clinic_id, week_ending)
);

-- Empty means not entered yet, which is different from zero.
create table clinic.week_numbers (
  clinic_id uuid not null,
  week_ending date not null,
  person_id text not null,
  billable_hours numeric check (billable_hours >= 0),
  new_patients numeric check (new_patients >= 0),
  evaluations numeric check (evaluations >= 0),
  charges numeric check (charges >= 0),
  cancels numeric check (cancels >= 0),
  discharges numeric check (discharges >= 0),
  dropouts numeric check (dropouts >= 0),
  booked_next_week numeric check (booked_next_week >= 0),
  hours_worked numeric check (hours_worked >= 0),
  primary key (clinic_id, week_ending, person_id),
  foreign key (clinic_id, week_ending) references clinic.weeks on delete cascade,
  foreign key (clinic_id, person_id) references clinic.people deferrable initially deferred   -- people with history can't be deleted, only marked as left
);
create index week_numbers_person on clinic.week_numbers (clinic_id, person_id);

create table clinic.months (
  clinic_id uuid not null references clinic.clinics on delete cascade,
  month date not null check (extract(day from month) = 1),
  active_patients numeric check (active_patients >= 0),
  new_patients numeric check (new_patients >= 0),
  billable_hours numeric check (billable_hours >= 0),
  charges numeric check (charges >= 0),
  write_offs numeric,
  collections numeric,
  receivable numeric,             -- typed in from billing, replaces the calculated figure
  note text check (length(note) <= 300),
  primary key (clinic_id, month)
);

create table clinic.month_expenses (
  clinic_id uuid not null references clinic.clinics on delete cascade,
  month date not null check (extract(day from month) = 1),
  total numeric,
  primary key (clinic_id, month)
);

create table clinic.referral_sources (
  clinic_id uuid not null references clinic.clinics on delete cascade,
  id text not null check (length(id) between 1 and 40),
  name text not null check (length(name) <= 120),
  position int not null default 0,
  primary key (clinic_id, id)
);

create table clinic.referral_counts (
  clinic_id uuid not null,
  source_id text not null,
  month date not null check (extract(day from month) = 1),
  referrals numeric check (referrals >= 0),
  primary key (clinic_id, source_id, month),
  foreign key (clinic_id, source_id) references clinic.referral_sources on delete cascade
);

-- Reserve, starting receivable, budget, saved plans and similar owner choices.
create table clinic.owner_settings (
  clinic_id uuid primary key references clinic.clinics on delete cascade,
  data jsonb not null default '{}' check (jsonb_typeof(data) = 'object' and length(data::text) < 200000)
);

-- ---------- users ----------
create table clinic.members (
  clinic_id uuid not null references clinic.clinics on delete cascade,
  user_id uuid not null references auth.users on delete cascade,
  email text not null,
  role text not null check (role in ('owner', 'office', 'clinician')),
  person_id text,
  joined_at timestamptz not null default now(),
  primary key (clinic_id, user_id),
  foreign key (clinic_id, person_id) references clinic.people deferrable initially deferred,
  check (role <> 'clinician' or person_id is not null)
);
create index members_user on clinic.members (user_id);

create table clinic.invites (
  id uuid primary key default gen_random_uuid(),
  clinic_id uuid not null references clinic.clinics on delete cascade,
  email text not null check (email = lower(email) and email like '%_@_%'),
  role text not null check (role in ('owner', 'office', 'clinician')),
  person_id text,
  code_hash bytea not null unique,   -- the code itself is shown once and never stored
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '14 days',
  accepted_at timestamptz,
  foreign key (clinic_id, person_id) references clinic.people on delete cascade,
  check (role <> 'clinician' or person_id is not null)
);
create index invites_clinic on clinic.invites (clinic_id);

create table clinic.change_log (
  id bigint generated always as identity primary key,
  clinic_id uuid not null references clinic.clinics on delete cascade,
  at timestamptz not null default now(),
  user_id uuid,
  who text,
  table_name text not null,
  action text not null,
  item jsonb not null,      -- which row
  before jsonb,             -- only the fields that changed
  after jsonb
);
create index change_log_recent on clinic.change_log (clinic_id, at desc);

-- ---------- helpers ----------
create function clinic_private.my_role(c uuid) returns text
language sql stable security definer set search_path = '' as
$$ select m.role from clinic.members m where m.clinic_id = c and m.user_id = (select auth.uid()) $$;

create function clinic_private.is_me(c uuid, p text) returns boolean
language sql stable security definer set search_path = '' as
$$ select exists (select 1 from clinic.members m where m.clinic_id = c and m.user_id = (select auth.uid()) and m.person_id = p) $$;

-- Records who changed what. Runs with its own rights so nobody can write to the log directly.
create function clinic_private.log_change() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  o jsonb := case when tg_op <> 'INSERT' then to_jsonb(old) end;
  n jsonb := case when tg_op <> 'DELETE' then to_jsonb(new) end;
  r jsonb := coalesce(n, o);
  b jsonb; a jsonb;
begin
  if tg_op = 'UPDATE' then
    select jsonb_object_agg(k.key, k.value), jsonb_object_agg(k.key, n -> k.key) into b, a
      from jsonb_each(o) k where k.value is distinct from n -> k.key;
    if b is null then return null; end if;
  else
    b := jsonb_strip_nulls(o); a := jsonb_strip_nulls(n);
  end if;
  -- Nothing to record against if the whole clinic is being deleted.
  if not exists (select 1 from clinic.clinics c where c.id = (r ->> 'clinic_id')::uuid) then return null; end if;
  insert into clinic.change_log (clinic_id, user_id, who, table_name, action, item, before, after)
  values ((r ->> 'clinic_id')::uuid, auth.uid(),
          (select m.email from clinic.members m where m.clinic_id = (r ->> 'clinic_id')::uuid and m.user_id = auth.uid()),
          tg_table_name, lower(tg_op),
          jsonb_strip_nulls(jsonb_build_object('id', r -> 'id', 'person_id', r -> 'person_id', 'user_id', r -> 'user_id',
            'week_ending', r -> 'week_ending', 'month', r -> 'month', 'source_id', r -> 'source_id')),
          b - 'code_hash', a - 'code_hash');
  return null;
end $$;

do $$ declare t text; begin
  foreach t in array array['people','person_terms','person_pay','weeks','week_numbers','months','month_expenses',
                           'referral_sources','referral_counts','owner_settings','members','invites'] loop
    execute format('create trigger log_change after insert or update or delete on clinic.%I for each row execute function clinic_private.log_change()', t);
  end loop;
end $$;

-- A clinic always keeps at least one owner. Rows are locked so two owners can't remove each other at once.
create function clinic_private.keep_an_owner() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if old.role = 'owner' and (tg_op = 'DELETE' or new.role <> 'owner')
     and exists (select 1 from clinic.clinics c where c.id = old.clinic_id for update)
     and not exists (select 1 from clinic.members m where m.clinic_id = old.clinic_id and m.role = 'owner' and m.user_id <> old.user_id) then
    raise exception 'A clinic needs at least one owner';
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end $$;
create trigger keep_an_owner before update or delete on clinic.members for each row execute function clinic_private.keep_an_owner();

create function clinic_private.make_invite(c uuid, email text, role text, person_id text) returns text
language plpgsql security definer set search_path = '' as $$
declare code text := replace(gen_random_uuid()::text, '-', '');
begin
  insert into clinic.invites (clinic_id, email, role, person_id, code_hash)
  values (c, lower(trim(email)), role, person_id, sha256(convert_to(code, 'UTF8')));
  return code;
end $$;

-- ---------- actions the app can call ----------
-- Owners only. Returns a code to put in the invite link. It is shown once.
create function clinic.create_invite(clinic_id uuid, email text, role text, person_id text default null) returns text
language plpgsql security definer set search_path = '' as $$
begin
  if clinic_private.my_role(create_invite.clinic_id) is distinct from 'owner' then
    raise exception 'Only an owner can invite people' using errcode = '42501';
  end if;
  return clinic_private.make_invite(create_invite.clinic_id, create_invite.email, create_invite.role, create_invite.person_id);
end $$;

-- The code and the invited email must both match. Returns the clinic joined.
create function clinic.accept_invite(code text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare i clinic.invites; mail text;
begin
  select lower(u.email) into mail from auth.users u where u.id = auth.uid();
  if mail is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  select * into i from clinic.invites v
    where v.code_hash = sha256(convert_to(accept_invite.code, 'UTF8')) and v.email = mail
      and v.accepted_at is null and v.expires_at > now() for update;
  if not found then raise exception 'This invite has expired, was already used, or is for a different email' using errcode = '42501'; end if;
  insert into clinic.members (clinic_id, user_id, email, role, person_id)
    values (i.clinic_id, auth.uid(), mail, i.role, i.person_id) on conflict do nothing;
  update clinic.invites v set accepted_at = now() where v.id = i.id;
  return i.clinic_id;
end $$;

-- For you, in the SQL editor only. The app can't call it.
create function clinic_private.start_clinic(name text, owner_email text) returns text
language plpgsql set search_path = '' as $$
declare c uuid;
begin
  insert into clinic.clinics (name) values (start_clinic.name) returning id into c;
  insert into clinic.owner_settings (clinic_id) values (c);
  return clinic_private.make_invite(c, owner_email, 'owner', null);
end $$;

-- ---------- access rules ----------
revoke all on schema clinic, clinic_private from public;
revoke all on all functions in schema clinic, clinic_private from public;
do $$ begin
  execute 'revoke all on all tables in schema clinic from anon, authenticated';
  execute 'revoke all on all functions in schema clinic, clinic_private from anon, authenticated';
end $$;
grant usage on schema clinic, clinic_private to authenticated;
grant execute on function clinic_private.my_role(uuid), clinic_private.is_me(uuid, text) to authenticated;
grant execute on function clinic.create_invite(uuid, text, text, text), clinic.accept_invite(text) to authenticated;

grant select, update (name) on clinic.clinics to authenticated;
grant select, insert, update, delete on clinic.people, clinic.person_terms, clinic.person_pay, clinic.weeks, clinic.week_numbers,
  clinic.months, clinic.month_expenses, clinic.referral_sources, clinic.referral_counts to authenticated;
grant select, insert, update on clinic.owner_settings to authenticated;
grant select, update (role, person_id), delete on clinic.members to authenticated;
grant select (id, clinic_id, email, role, person_id, created_at, expires_at, accepted_at), delete on clinic.invites to authenticated;
grant select on clinic.change_log to authenticated;

do $$ declare t text; begin
  for t in select tablename from pg_tables where schemaname = 'clinic' loop
    execute format('alter table clinic.%I enable row level security', t);
  end loop;
  -- owners: everything the grants above allow
  foreach t in array array['people','person_terms','person_pay','weeks','week_numbers','months','month_expenses',
                           'referral_sources','referral_counts','owner_settings','members','invites'] loop
    execute format('create policy owner_all on clinic.%I for all to authenticated using (clinic_private.my_role(clinic_id) = ''owner'') with check (clinic_private.my_role(clinic_id) = ''owner'')', t);
  end loop;
  -- office: day-to-day numbers
  foreach t in array array['weeks','week_numbers','months','referral_sources','referral_counts'] loop
    execute format('create policy office_all on clinic.%I for all to authenticated using (clinic_private.my_role(clinic_id) = ''office'') with check (clinic_private.my_role(clinic_id) = ''office'')', t);
  end loop;
  foreach t in array array['people','person_terms'] loop
    execute format('create policy office_read on clinic.%I for select to authenticated using (clinic_private.my_role(clinic_id) = ''office'')', t);
  end loop;
end $$;

create policy member_read on clinic.clinics for select to authenticated using (clinic_private.my_role(id) is not null);
create policy owner_rename on clinic.clinics for update to authenticated using (clinic_private.my_role(id) = 'owner') with check (clinic_private.my_role(id) = 'owner');
create policy own_row on clinic.members for select to authenticated using (user_id = (select auth.uid()));
create policy own_person on clinic.people for select to authenticated using (clinic_private.is_me(clinic_id, id));
create policy own_terms on clinic.person_terms for select to authenticated using (clinic_private.is_me(clinic_id, person_id));
create policy own_numbers on clinic.week_numbers for select to authenticated using (clinic_private.is_me(clinic_id, person_id));
create policy owner_read on clinic.change_log for select to authenticated using (clinic_private.my_role(clinic_id) = 'owner');

commit;
