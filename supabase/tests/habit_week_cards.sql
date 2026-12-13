-- constrained-sql-fixture: true
begin;
select public.sql_fixture_create_auth_user('48500000-0000-0000-0000-000000000001','habit-week@example.test');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"48500000-0000-0000-0000-000000000001"}',true);
do $$
declare
  habit uuid;
  day date := current_date - 2;
  blank jsonb := '{"completed":false,"skipped":false,"over_limit_confirmed":false,"moments":[]}';
  lapse jsonb := '{"completed":false,"skipped":false,"over_limit_confirmed":false,"moments":[{"id":"moment-1","kind":"occurred","time":null}]}';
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
  begin
    perform public.set_habit_completion_atomically(habit,auth.uid(),day,true,current_date);
    raise exception 'Web writer accepted an over-limit completion';
  exception when raise_exception then
    if sqlerrm <> 'The recorded occurrences exceed the daily goal' then raise; end if;
  end;
  perform public.save_habit_day(habit,day,lapse,blank);
  perform public.save_habit_day(habit,day,blank,kept);
  if not (select completed from public.habit_logs where habit_id=habit and logged_date=day)
    then raise exception 'Web completion was not updated'; end if;
  insert into public.habits(user_id,name,frequency,tracking_mode,occurrence_limit,tracking_start)
    values(auth.uid(),'Less scrolling','{"type":"daily"}','reduce',1,day) returning id into habit;
  lapse := jsonb_set(lapse,'{moments}',(lapse->'moments') || '[{"id":"moment-2","kind":"occurred","time":null}]'::jsonb);
  perform public.save_habit_day(habit,day,blank,lapse);
  perform public.save_habit_day(habit,day,lapse,jsonb_set(lapse,'{over_limit_confirmed}','true'));
  if not (select over_limit_confirmed and not completed from public.habit_logs where habit_id=habit and logged_date=day)
    then raise exception 'Over-limit confirmation credited the goal'; end if;
  insert into public.habits(user_id,name,frequency,tracking_start)
    values(auth.uid(),'Walk','{"type":"daily"}',day) returning id into habit;
  perform public.save_habit_day(habit,day,blank,jsonb_set(blank,'{skipped}','true'));
  perform public.set_habit_completion_atomically(habit,auth.uid(),day,true,current_date);
  if not (select completed and not skipped from public.habit_logs where habit_id=habit and logged_date=day)
    then raise exception 'Web completion left a skip'; end if;
  if has_function_privilege('anon','public.save_habit_day(uuid,date,jsonb,jsonb)','execute')
    then raise exception 'Anonymous writes allowed'; end if;
end;
$$;
rollback;
