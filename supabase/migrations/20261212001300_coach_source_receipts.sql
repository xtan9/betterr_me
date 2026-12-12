alter table public.assistant_messages add column coach_source_ids uuid[] not null default '{}';
do $migration$
declare body text:=pg_get_functiondef('planner_private.assistant_finish_turn(uuid,text,jsonb)'::regprocedure);
  marker text:=$old$insert into public.assistant_messages(conversation_id,user_id,role,content,request_id) values(c.id,owner_id,'assistant',p_output->>'message',p_id);$old$;
begin
  if strpos(body,marker)=0 then raise exception 'Missing Assistant message write contract'; end if;
  body:=replace(body,marker,$new$
    insert into public.assistant_messages(conversation_id,user_id,role,content,request_id,coach_source_ids,coach_recallable)
    values(c.id,owner_id,'assistant',p_output->>'message',p_id,array(
      select distinct m.id from jsonb_array_elements_text(coalesce(p_output->'ui'->'memorySources','[]'::jsonb)) ref
      join public.assistant_messages m on m.id=ref::uuid and m.user_id=owner_id
      join public.assistant_conversations orig on orig.id=m.conversation_id and orig.user_id=owner_id
      where c.coach_id is not null and orig.coach_id=c.coach_id and (m.role='user' or m.coach_recallable) limit 8
    ),c.coach_id is not null and coalesce(p_output->'ui'->'allowCoachRecall'='true'::jsonb,false) and not exists (
      select 1 from public.assistant_messages prior where prior.conversation_id=c.id and prior.user_id=owner_id
        and prior.role='assistant' and not prior.coach_recallable
    ));
  $new$);
  execute body;
end $migration$;
notify pgrst,'reload schema';
