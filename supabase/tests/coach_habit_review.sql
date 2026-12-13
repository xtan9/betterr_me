-- constrained-sql-fixture: true
begin;
select set_config('test.coach_sequence',last_value::text,true),
       set_config('test.coach_sequence_called',is_called::text,true)
  from public.assistant_messages_sequence_seq;
select public.sql_fixture_create_auth_user('48510000-0000-0000-0000-000000000001','coach-habit-one@example.test');
select public.sql_fixture_create_auth_user('48510000-0000-0000-0000-000000000002','coach-habit-two@example.test');
set local role authenticated;
select set_config('request.jwt.claims','{"role":"authenticated","sub":"48510000-0000-0000-0000-000000000001"}',true);
do $$
declare
 h uuid; c uuid:=gen_random_uuid(); first_turn uuid:=gen_random_uuid(); correction uuid:=gen_random_uuid(); stale uuid:=gen_random_uuid(); closing uuid:=gen_random_uuid();
 target date:=current_date-1; review jsonb; output jsonb:='{"message":"Review","intent":"conversation","planning":null,"missing":[],"ui":{"quickReplies":[]},"capture":{"message":"Review","items":[]},"memoryUpdates":[]}';
 answer jsonb; result text; day_state jsonb; blank jsonb:='{"completed":false,"skipped":false,"over_limit_confirmed":false,"moments":[]}';
begin
 insert into public.habits(user_id,name,frequency,tracking_mode,tracking_start) values(auth.uid(),'Tea','{"type":"daily"}','quit',target-2) returning id into h;
 review:=jsonb_build_object('kind','habit','habitId',h,'name','Tea','action','avoided','entryId',first_turn,'date',target,'dayVersion',null);
 perform public.assistant_begin_turn(first_turn,c,true,repeat('a',64),'[{"role":"user","content":"Log one resisted urge"}]');
 answer:=public.assistant_finish_turn(first_turn,repeat('a',64),jsonb_set(output,'{ui,recordReview}',review));
 if answer->>'status'<>'complete' then raise exception 'Preview failed %',answer;end if;
 if exists(select from public.habit_logs where habit_id=h) then raise exception 'Preview wrote a habit';end if;
 if public.confirm_coach_habit(first_turn)<>'saved' or public.confirm_coach_habit(first_turn)<>'saved' then raise exception 'Confirmation failed';end if;
 perform public.assistant_begin_turn(correction,c,false,repeat('b',64),'[{"role":"user","content":"Actually the day before"}]');
 perform public.assistant_finish_turn(correction,repeat('b',64),jsonb_set(output,'{ui,recordReview}',review||jsonb_build_object('date',target-1)));
 if public.confirm_coach_habit(correction)<>'saved' then raise exception 'Correction failed';end if;
 if public.confirm_coach_habit(first_turn)<>'saved' then raise exception 'Lost reply was not recoverable';end if;
 if (select sum(jsonb_array_length(moments)) from public.habit_logs where habit_id=h)<>1 or not exists(select from public.habit_logs where habit_id=h and logged_date=target-1 and moments->0->>'kind'='avoided' and not completed) then raise exception 'Wrong day, count or outcome';end if;
 perform public.assistant_begin_turn(stale,c,false,repeat('c',64),'[{"role":"user","content":"Move it again"}]');
 perform public.assistant_finish_turn(stale,repeat('c',64),jsonb_set(output,'{ui,recordReview}',review||jsonb_build_object('date',target-2)));
 select jsonb_build_object('completed',completed,'skipped',skipped,'over_limit_confirmed',over_limit_confirmed,'moments',moments) into day_state from public.habit_logs where habit_id=h and logged_date=target-1;
 perform public.save_habit_day(h,target-1,day_state,blank);
 if public.confirm_coach_habit(stale)<>'changed' or exists(select from public.habit_logs where habit_id=h and logged_date=target-2) then raise exception 'Manual undo overwritten';end if;
 perform public.assistant_begin_turn(closing,c,false,repeat('d',64),'[{"role":"user","content":"Close the day"}]');
 perform public.assistant_finish_turn(closing,repeat('d',64),jsonb_set(output,'{ui,recordReview}',review||jsonb_build_object('date',target-2,'entryId',closing,'action','closeDay','dayOutcome','met')));
 result:=public.confirm_coach_habit(closing);
 if result<>'saved' or not exists(select from public.habit_logs where habit_id=h and logged_date=target-2 and completed and jsonb_array_length(moments)=0) then raise exception 'Wrong close-day result';end if;
 perform set_config('request.jwt.claims','{"role":"authenticated","sub":"48510000-0000-0000-0000-000000000002"}',true);
 if public.confirm_coach_habit(correction)='saved' then raise exception 'Foreign receipt visible';end if;
end $$;
reset role;
select setval('public.assistant_messages_sequence_seq',current_setting('test.coach_sequence')::bigint,current_setting('test.coach_sequence_called')::boolean);
rollback;
