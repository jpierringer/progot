-- Clinic scorecard: enrichment hours (such as swim classes) and PTO hours for each clinician, each week.
-- It also calls the schedule column "Advanced schedule" in the Monday email, and keeps dollar entry to owners.
-- Run after 05_account.sql. Nothing to edit. Safe to run twice. It changes none of the numbers already entered.

begin;

do $$ begin
  if to_regclass('clinic.month_money') is null then
    raise exception 'Run the roles update (02_roles.sql) first, then run this again';
  end if;
end $$;

alter table clinic.week_numbers
  add column if not exists enrichment_hours numeric check (enrichment_hours between 0 and 168),
  add column if not exists pto_hours numeric check (pto_hours between 0 and 168);

comment on column clinic.week_numbers.enrichment_hours is 'Hours teaching classes such as swim. Empty means none';
comment on column clinic.week_numbers.pto_hours is 'Paid time off. Part of hours_worked, which is every hour paid that week';

-- The Monday email lists missing numbers by name, so it uses the same words as the app.
do $$ declare f regprocedure := to_regprocedure('clinic_private.week_missing(uuid,date,boolean)'); begin
  if f is not null then execute replace(pg_get_functiondef(f), 'Booked for next week', 'Advanced schedule'); end if;
end $$;

-- Managers can still read charges, income and monthly billing, but only owners can add, change or remove them.
do $$ declare t text; begin
  foreach t in array array['week_income','week_charges','month_money'] loop
    execute format('drop policy if exists manager_all on clinic.%I', t);
    execute format('drop policy if exists manager_read on clinic.%I', t);
    execute format('create policy manager_read on clinic.%I for select to authenticated using (clinic_private.my_role(clinic_id) = ''manager'')', t);
  end loop;
end $$;

-- So the Monday email only asks owners for missing dollar amounts.
do $$ declare f regprocedure := to_regprocedure('clinic_private.send_reminders(timestamptz)'); begin
  if f is not null then execute replace(pg_get_functiondef(f), 'r.role in (''owner'', ''manager''))', 'r.role = ''owner'')'); end if;
end $$;

commit;

notify pgrst, 'reload schema';

select 'Done. Enrichment and PTO hours are ready, and only owners can enter dollar amounts. Reload Clinic scorecard' as result;
