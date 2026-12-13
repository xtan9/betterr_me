-- constrained-sql-fixture: true
begin;
select public.sql_fixture_create_auth_user('48500000-0000-0000-0000-000000000001','habit-week@example.test');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"48500000-0000-0000-0000-000000000001"}',true);
do $$
declare
  habit uuid;
  day date := current_date - 2;
  blank jsonb := '{"completed":false,"skipped":false,"moments":[]}';
  lapse jsonb := '{"completed":false,"skipped":false,"moments":[{"id":"moment-1","kind":"occurred","time":null}]}';
  kept jsonb := jsonb_set(blank,'{completed}','true');
begin
  insert into public.habits(user_id,name,frequency,tracking_mode,tracking_start)
    values(auth.uid(),'Evening videos','{"type":"daily"}','quit',day) returning id into habit;
  perform public.save_habit_day(habit,day,blank,lapse);
  perform public.save_habit_day(habit,day,blank,lapse);
  if (select jsonb_array_length(moments) from public.habit_logs where habit_id=habit and logged_date=day) <> 1
    then raise exception 'Retry duplicated an occurrence'; end if;
  begin
    perform public.save_habit_day(habit,day,blank,kept);
    raise exception 'Stale edit overwrote the day';
  exception when serialization_failure then null;
  end;
  perform public.save_habit_day(habit,day,lapse,blank);
  perform public.save_habit_day(habit,day,blank,kept);
  if not (select completed from public.habit_logs where habit_id=habit and logged_date=day)
    then raise exception 'Web completion was not updated'; end if;
  if has_function_privilege('anon','public.save_habit_day(uuid,date,jsonb,jsonb)','execute')
    then raise exception 'Anonymous writes allowed'; end if;
end;
$$;
rollback;
