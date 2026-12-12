-- constrained-sql-fixture: true
begin;
select public.sql_fixture_create_auth_user('61500000-0000-4000-8000-000000000081','portrait-one@example.test');
select public.sql_fixture_create_auth_user('61500000-0000-4000-8000-000000000082','portrait-two@example.test');
select set_config('request.jwt.claims','{"sub":"61500000-0000-4000-8000-000000000081","role":"authenticated"}',true);
set local role authenticated;
insert into public.assistant_coach_profiles values
  (auth.uid(),'training','阿哲','glasses','61500000-0000-4000-8000-000000000001'),
  (auth.uid(),'planning',null,'jo',gen_random_uuid());
do $$
declare affected integer;
begin
  update public.assistant_coach_profiles set avatar='smile', revision=gen_random_uuid()
   where user_id=auth.uid() and coach_id='training' and revision='61500000-0000-4000-8000-000000000001';
  if not found then raise exception 'Owner edit failed'; end if;
  update public.assistant_coach_profiles set display_name='Stale'
   where user_id=auth.uid() and coach_id='training' and revision='61500000-0000-4000-8000-000000000001';
  get diagnostics affected = row_count;
  if affected<>0 or (select display_name from public.assistant_coach_profiles where coach_id='training') <> '阿哲'
    or (select avatar from public.assistant_coach_profiles where coach_id='planning') <> 'jo' then raise exception 'Scoped edit failed'; end if;
end $$;
select set_config('request.jwt.claims','{"sub":"61500000-0000-4000-8000-000000000082","role":"authenticated"}',true);
do $$
begin
  if exists(select 1 from public.assistant_coach_profiles) then raise exception 'Another account could see identity'; end if;
  update public.assistant_coach_profiles set display_name='Unexpected';
  if found then raise exception 'Another account could edit identity'; end if;
end $$;
rollback;
