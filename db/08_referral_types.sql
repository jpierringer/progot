-- Clinic scorecard: splits each week's referrals into OT, PT and speech.
-- Run after 07_hours_and_managers.sql. Nothing to edit. Safe to run twice. It changes none of the numbers already entered.
-- The referrals column stays as the week's total, so older weeks and the Monday email keep working.

begin;

do $$ begin
  if to_regclass('clinic.weeks') is null then
    raise exception 'Run the clinic setup (01_clinic_setup.sql) first, then run this again';
  end if;
end $$;

alter table clinic.weeks
  add column if not exists referrals_ot numeric check (referrals_ot >= 0),
  add column if not exists referrals_pt numeric check (referrals_pt >= 0),
  add column if not exists referrals_speech numeric check (referrals_speech >= 0);

comment on column clinic.weeks.referrals is 'Total for the week. The app adds it up when referrals are split by type';
comment on column clinic.weeks.referrals_ot is 'Occupational therapy referrals. Empty means not entered';
comment on column clinic.weeks.referrals_pt is 'Physical therapy referrals. Empty means not entered';
comment on column clinic.weeks.referrals_speech is 'Speech therapy referrals. Empty means not entered';

commit;

notify pgrst, 'reload schema';

select 'Done. Weekly referrals can be split into OT, PT and speech. Reload Clinic scorecard' as result;
