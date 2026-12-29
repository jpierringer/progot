-- Clinic scorecard: roles that match OMS. Run once, after 01_clinic_setup.sql.
-- It all succeeds or nothing is changed. Existing numbers, users and invites are kept.
--
--   owner       everything
--   manager     weekly and monthly numbers with charges, write-offs, collections and income.
--               No expenses, profit, pay or plans. (This was called office.)
--               Can invite and remove front desk and clinician users, but not owners or managers
--   front desk  weekly activity, monthly patients and hours, and referrals. No dollar amounts
--   clinician   sees their own weekly activity and targets. No dollar amounts, and changes nothing
--
-- Dollar amounts move into tables of their own, so the database refuses them to the last two roles.

begin;

alter table clinic.people
  add column if not exists expected_from date,
  add column if not exists ramp jsonb check (ramp is null or (jsonb_typeof(ramp) = 'array' and length(ramp::text) < 400));

create table clinic.person_money (
  clinic_id uuid not null,
  person_id text not null,
  goal_avg_charge numeric check (goal_avg_charge >= 0),
  goal_avg_charge_low numeric check (goal_avg_charge_low >= 0),
  primary key (clinic_id, person_id),
  foreign key (clinic_id, person_id) references clinic.people on delete cascade
);
create table clinic.week_income (
  clinic_id uuid not null,
  week_ending date not null,
  gross_income numeric check (gross_income >= 0),
  primary key (clinic_id, week_ending),
  foreign key (clinic_id, week_ending) references clinic.weeks on delete cascade
);
create table clinic.week_charges (
  clinic_id uuid not null,
  week_ending date not null,
  person_id text not null,
  charges numeric check (charges >= 0),
  primary key (clinic_id, week_ending, person_id),
  foreign key (clinic_id, week_ending, person_id) references clinic.week_numbers on delete cascade
);
create table clinic.month_money (
  clinic_id uuid not null,
  month date not null,
  charges numeric check (charges >= 0),
  write_offs numeric,
  collections numeric,
  receivable numeric,
  primary key (clinic_id, month),
  foreign key (clinic_id, month) references clinic.months on delete cascade
);

insert into clinic.person_money select clinic_id, id, goal_avg_charge, goal_avg_charge_low from clinic.people
  where coalesce(goal_avg_charge, 0) <> 0 or coalesce(goal_avg_charge_low, 0) <> 0;
insert into clinic.week_income select clinic_id, week_ending, gross_income from clinic.weeks where gross_income is not null;
insert into clinic.week_charges select clinic_id, week_ending, person_id, charges from clinic.week_numbers where charges is not null;
insert into clinic.month_money select clinic_id, month, charges, write_offs, collections, receivable from clinic.months
  where num_nonnulls(charges, write_offs, collections, receivable) > 0;

alter table clinic.people drop column goal_avg_charge, drop column goal_avg_charge_low;
alter table clinic.weeks drop column gross_income;
alter table clinic.week_numbers drop column charges;
alter table clinic.months drop column charges, drop column write_offs, drop column collections, drop column receivable;

-- Role names
alter table clinic.members drop constraint members_role_check;
alter table clinic.invites drop constraint invites_role_check;
update clinic.members set role = 'manager' where role = 'office';
update clinic.invites set role = 'manager' where role = 'office';
alter table clinic.members add constraint members_role_check check (role in ('owner', 'manager', 'desk', 'clinician'));
alter table clinic.invites add constraint invites_role_check check (role in ('owner', 'manager', 'desk', 'clinician'));

-- Access
do $$ declare t text; begin
  foreach t in array array['weeks','week_numbers','months','referral_sources','referral_counts'] loop
    execute format('drop policy office_all on clinic.%I', t);
    execute format('create policy activity_all on clinic.%I for all to authenticated using (clinic_private.my_role(clinic_id) in (''manager'', ''desk'')) with check (clinic_private.my_role(clinic_id) in (''manager'', ''desk''))', t);
  end loop;
  foreach t in array array['people','person_terms'] loop
    execute format('drop policy office_read on clinic.%I', t);
    execute format('create policy team_read on clinic.%I for select to authenticated using (clinic_private.my_role(clinic_id) in (''manager'', ''desk''))', t);
  end loop;
  foreach t in array array['person_money','week_income','week_charges','month_money'] loop
    execute format('alter table clinic.%I enable row level security', t);
    execute format('revoke all on clinic.%I from anon, authenticated', t);
    execute format('grant select, insert, update, delete on clinic.%I to authenticated', t);
    execute format('create policy owner_all on clinic.%I for all to authenticated using (clinic_private.my_role(clinic_id) = ''owner'') with check (clinic_private.my_role(clinic_id) = ''owner'')', t);
    execute format('create trigger log_change after insert or update or delete on clinic.%I for each row execute function clinic_private.log_change()', t);
  end loop;
  foreach t in array array['week_income','week_charges','month_money'] loop
    execute format('create policy manager_all on clinic.%I for all to authenticated using (clinic_private.my_role(clinic_id) = ''manager'') with check (clinic_private.my_role(clinic_id) = ''manager'')', t);
  end loop;
end $$;
create policy manager_read on clinic.person_money for select to authenticated using (clinic_private.my_role(clinic_id) = 'manager');

-- Managers keep the day-to-day users current when owners are away.
create policy manager_read on clinic.members for select to authenticated using (clinic_private.my_role(clinic_id) = 'manager');
create policy manager_change on clinic.members for update to authenticated
  using (clinic_private.my_role(clinic_id) = 'manager' and role in ('desk', 'clinician'))
  with check (clinic_private.my_role(clinic_id) = 'manager' and role in ('desk', 'clinician'));
create policy manager_remove on clinic.members for delete to authenticated
  using (clinic_private.my_role(clinic_id) = 'manager' and role in ('desk', 'clinician'));
create policy manager_read on clinic.invites for select to authenticated using (clinic_private.my_role(clinic_id) = 'manager');
create policy manager_remove on clinic.invites for delete to authenticated
  using (clinic_private.my_role(clinic_id) = 'manager' and role in ('desk', 'clinician'));

create or replace function clinic.create_invite(clinic_id uuid, email text, role text, person_id text default null) returns text
language plpgsql security definer set search_path = '' as $$
declare mine text := clinic_private.my_role(create_invite.clinic_id);
begin
  if mine is distinct from 'owner' and not (mine is not distinct from 'manager' and coalesce(create_invite.role, '') in ('desk', 'clinician')) then
    raise exception 'Your role cannot invite this kind of user' using errcode = '42501';
  end if;
  return clinic_private.make_invite(create_invite.clinic_id, create_invite.email, create_invite.role, create_invite.person_id);
end $$;

commit;

notify pgrst, 'reload schema';

select 'Done. Roles are now owner, manager, front desk and clinician' as result;
