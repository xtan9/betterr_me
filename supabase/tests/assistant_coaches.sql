-- constrained-sql-fixture: true
begin;
select public.sql_fixture_create_auth_user('61400000-0000-4000-8000-000000000091','coach-team@example.test');
select set_config('request.jwt.claims','{"sub":"61400000-0000-4000-8000-000000000091","role":"authenticated"}',true);
do $$
declare
  old_chat uuid := gen_random_uuid();
  new_chat uuid := gen_random_uuid();
  request_id uuid := gen_random_uuid();
  payload jsonb := '[{"role":"user","content":"Prepare my leg session"}]';
  result jsonb;
  sequence_value bigint;
  sequence_called boolean;
begin
  select last_value,is_called into sequence_value,sequence_called from public.assistant_messages_sequence_seq;
  set local role authenticated;
  result := public.assistant_begin_turn(gen_random_uuid(),old_chat,true,repeat('a',64),payload);
  if result->>'status' is distinct from 'prepared' then raise exception 'Legacy creation failed'; end if;
  result := public.assistant_begin_turn(request_id,new_chat,true,repeat('b',64),payload,'training');
  if result->>'status' is distinct from 'prepared'
    or not (result ? 'referenceAt' and result ? 'referenceTimezone')
    or (select coach_id from public.assistant_conversations where id=new_chat) is distinct from 'training' then
    raise exception 'Training conversation lost its role';
  end if;
  if public.assistant_begin_turn(request_id,new_chat,true,repeat('b',64),payload,'training') is distinct from result
    or (select count(*) from public.assistant_messages where conversation_id=new_chat)<>1 then
    raise exception 'Retry duplicated the opening turn';
  end if;
  if public.assistant_begin_turn(gen_random_uuid(),new_chat,false,repeat('c',64),payload,'planning')->>'status' is distinct from 'conflict'
    or public.assistant_begin_turn(gen_random_uuid(),old_chat,false,repeat('d',64),payload,'training')->>'status' is distinct from 'conflict' then
    raise exception 'Wrong coach accepted the conversation';
  end if;
  if public.assistant_begin_turn(gen_random_uuid(),new_chat,false,repeat('e',64),payload)->>'status' is distinct from 'conflict' then
    raise exception 'An unscoped client continued a coached conversation';
  end if;
  if (select coach_id from public.assistant_conversations where id=old_chat) is not null then
    raise exception 'Legacy conversation was reassigned';
  end if;
  result := public.assistant_finish_turn(request_id,repeat('b',64),
    '{"message":"Okay","intent":"conversation","planning":null,"missing":[],"ui":{"quickReplies":[]},"capture":{"message":"Okay","items":[]},"memoryUpdates":[{"operation":"upsert","kind":"preference","key":"training-time","content":"Forty minutes on weekdays","confidence":1,"temporality":"durable"}]}');
  if result->>'status' is distinct from 'complete' or exists (select 1 from public.user_memories where key='training-time') then
    raise exception 'A private coaching preference was exposed to the unscoped Assistant';
  end if;
  if not exists (select 1 from public.coach_memory_list('training') m where m.key='training-time')
    or exists (select 1 from public.coach_memory_list('planning') m where m.key='training-time') then
    raise exception 'Coach memory was lost or shared with a different coach';
  end if;
  if not exists (select 1 from public.coach_recall('training',array['leg'],null,null,null,0) where conversation_id=new_chat and content='Prepare my leg session')
    or exists (select 1 from public.coach_recall('planning',array['leg'],null,null,null,0) where conversation_id=new_chat) then
    raise exception 'Old messages must be discoverable only by the coach who received them';
  end if;
  -- A kept statement precedes the 40-message active window and two later topics.
  declare older uuid:=gen_random_uuid(); other_thread uuid:=gen_random_uuid(); first_id uuid;
    next_req uuid:=gen_random_uuid(); receipt jsonb; other_owner uuid:='61400000-0000-4000-8000-000000000092';
  begin
    receipt:=public.assistant_begin_turn(gen_random_uuid(),older,true,repeat('e',64),
      jsonb_build_array(jsonb_build_object('role','user','content','Weekends can run longer.')) ||
      (select jsonb_agg(jsonb_build_object('role','user','content','Log number '||n) order by n) from generate_series(1,39) n),'training');
    select id into strict first_id from public.assistant_messages where conversation_id=older and content='Weekends can run longer.';
    for n in 40..45 loop
      receipt:=public.assistant_begin_turn(gen_random_uuid(),older,false,repeat('e',64),jsonb_build_array(jsonb_build_object('role','user','content','Log number '||n)),'training');
    end loop;
    if not exists(select 1 from public.coach_recall('training',array['weekends'],now()-interval '1 hour',now()+interval '1 hour',null,0) where id=first_id)
      or exists(select 1 from public.coach_recall('training',array['weekends'],now()+interval '1 day',null,null,0) where id=first_id)
      or public.coach_memory_source('planning',first_id) is not null then raise exception 'Source date or coach scope mismatch'; end if;
    if (select count(*) from public.coach_recall('training',array['Log number'],null,null,null,40))<>5 then raise exception 'Cannot page through old evidence'; end if;
    receipt:=public.assistant_begin_turn(next_req,other_thread,true,repeat('f',64),'[{"role":"user","content":"Today I have twenty minutes"}]','training');
    receipt:=public.assistant_finish_turn(next_req,repeat('f',64),jsonb_build_object('message','Noted','intent','conversation','planning',null,'missing','[]'::jsonb,
      'ui',jsonb_build_object('quickReplies','[]'::jsonb,'memoryVersion',receipt->'memoryVersion','memorySources',jsonb_build_array(first_id),'allowCoachRecall',true,'sourceProof',repeat('a',64)),
      'capture','{"message":"Noted","items":[]}'::jsonb,'memoryUpdates','[{"operation":"upsert","kind":"current_state","key":"training-time","content":"Twenty minutes today","confidence":1,"temporality":"temporary","validFor":{"amount":1,"unit":"today"}}]'::jsonb));
    if receipt->>'status' is distinct from 'complete' or not exists(select 1 from public.assistant_messages msg where msg.request_id=next_req and coach_recallable and coach_source_ids=array[first_id])
      or not exists(select 1 from public.coach_memory_list('training') where temporality='temporary' and effective_until=
        (select ((created_at at time zone reference_timezone)::date+1)::timestamp at time zone reference_timezone from public.assistant_turns where id=next_req))
      then raise exception 'Timed exception or verified source receipt lost'; end if;
    perform set_config('request.jwt.claims',jsonb_build_object('sub',other_owner,'role','authenticated')::text,true);
    if public.coach_memory_source('training',first_id) is not null or exists(select 1 from public.coach_recall('training',array['weekends'],null,null,null,0)) then raise exception 'Another owner could recall private history'; end if;
    perform set_config('request.jwt.claims','{"sub":"61400000-0000-4000-8000-000000000091","role":"authenticated"}',true);
  end;
  declare remembered public.user_memories; receipt jsonb;
  begin
    select * into strict remembered from public.coach_memory_list('training') where key='training-time' and temporality='durable';
    receipt:=public.change_coach_memory('planning',remembered.id,remembered.updated_at,'forget',null);
    if receipt->>'status' is distinct from 'not-found' then raise exception 'Another coach mutated a private fact'; end if;
    receipt:=public.change_coach_memory('training',remembered.id,remembered.updated_at,'edit','Up to an hour on weekdays');
    if receipt->>'status' is distinct from 'complete' then raise exception 'Correction failed'; end if;
    if public.change_coach_memory('training',remembered.id,remembered.updated_at,'forget',null)->>'status' is distinct from 'conflict' then
      raise exception 'A stale correction won';
    end if;
    select * into strict remembered from public.coach_memory_list('training') where key='training-time' and temporality='durable';
    receipt:=public.change_coach_memory('training',remembered.id,remembered.updated_at,'forget',null);
    if receipt->>'status' is distinct from 'complete' or exists(select 1 from public.coach_memory_list('training') where key='training-time' and temporality='durable')
      or not exists(select 1 from public.coach_memory_list('training') where key='training-time' and temporality='temporary')
      or exists(select 1 from public.coach_recall('training',array['leg'],null,null,null,0) where conversation_id=new_chat) then
      raise exception 'A forgotten source was recalled';
    end if;
    if public.coach_memory_source('training',remembered.source_message_id)->>'conversationId' is distinct from new_chat::text then
      raise exception 'Manual source reading lost its original conversation';
    end if;
  end;
  reset role;
  perform setval('public.assistant_messages_sequence_seq',sequence_value,sequence_called);
end $$;
rollback;
