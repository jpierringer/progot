-- Clinic scorecard: start and termination dates for each person.
-- Run after 02_roles.sql. Safe to run twice. Only owners can see or change these.

begin;

do $$ begin
  if to_regclass('clinic.person_money') is null then
    raise exception 'Run the roles update (02_roles.sql) first, then run this again';
  end if;
end $$;

create table if not exists clinic.person_dates (
  clinic_id uuid not null,
  person_id text not null,
  started_on date check (started_on between '1950-01-01' and '2100-01-01'),
  ended_on date check (ended_on between '1950-01-01' and '2100-01-01'),
  primary key (clinic_id, person_id),
  foreign key (clinic_id, person_id) references clinic.people on delete cascade
);

alter table clinic.person_dates enable row level security;
revoke all on clinic.person_dates from anon, authenticated;
grant select, insert, update, delete on clinic.person_dates to authenticated;

drop policy if exists owner_all on clinic.person_dates;
create policy owner_all on clinic.person_dates for all to authenticated
  using (clinic_private.my_role(clinic_id) = 'owner') with check (clinic_private.my_role(clinic_id) = 'owner');

drop trigger if exists log_change on clinic.person_dates;
create trigger log_change after insert or update or delete on clinic.person_dates
  for each row execute function clinic_private.log_change();

commit;

notify pgrst, 'reload schema';

select 'Done. People can now have start and termination dates' as result;
