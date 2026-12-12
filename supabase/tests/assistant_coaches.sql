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
  reset role;
  perform setval('public.assistant_messages_sequence_seq',sequence_value,sequence_called);
end $$;
rollback;
