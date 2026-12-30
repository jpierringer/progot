-- Clinic scorecard: a display name for each user, shown on the Users page.
-- Run after 03_dates.sql. Safe to run twice. People can change only their own name.

begin;

do $$ begin
  if to_regclass('clinic.person_money') is null then
    raise exception 'Run the roles update (02_roles.sql) first, then run this again';
  end if;
end $$;

alter table clinic.members add column if not exists display_name text
  check (char_length(btrim(display_name)) between 1 and 80);

create or replace function clinic.set_my_name(new_name text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  update clinic.members m set display_name = nullif(btrim(new_name), '')
    where m.user_id = auth.uid() and m.display_name is distinct from nullif(btrim(new_name), '');
end $$;

revoke all on function clinic.set_my_name(text) from public, anon, authenticated;
grant execute on function clinic.set_my_name(text) to authenticated;

commit;

notify pgrst, 'reload schema';

select 'Done. People can now have a name on the Users page' as result;
