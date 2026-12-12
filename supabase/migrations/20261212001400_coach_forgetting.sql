-- The reply model receives only candidates cleared against this coach's exclusions.
-- Keep the excluded text out of the normal memory list and the conversation UI.
create function planner_private.coach_forget_rules(p_coach text)
returns table(content text) language sql stable security definer set search_path='' as $$
  select distinct m.content from public.user_memories m where m.user_id=(select auth.uid())
    and p_coach in ('training','planning') and (m.coach_id=p_coach or m.coach_id is null) and m.status='deleted'

$$;
create function public.coach_forget_rules(p_coach text,p_offset integer)
returns table(content text) language sql stable security invoker set search_path='' as $$
  select * from planner_private.coach_forget_rules(p_coach) order by content limit 100 offset greatest(0,p_offset)
$$;
revoke all on function planner_private.coach_forget_rules(text), public.coach_forget_rules(text,integer) from public,anon;
grant execute on function planner_private.coach_forget_rules(text), public.coach_forget_rules(text,integer) to authenticated;
do $migration$
declare body text:=pg_get_functiondef('planner_private.assistant_finish_turn(uuid,text,jsonb)'::regprocedure);
  marker text:='-- All writes below roll back together on validation, ownership or conflict failures.';
begin
  if strpos(body,marker)=0 then raise exception 'Missing assistant turn write contract'; end if;
  body:=replace(body,marker,$guard$
    -- Check after taking the owner lock. An answer generated from stale context
    -- must not be published when a concurrent correction or removal won.
    if c.coach_id is not null and p_output->'ui' ? 'memoryVersion' and
      (p_output->'ui'->>'memoryVersion')::timestamptz is distinct from (select max(m.updated_at)
        from public.user_memories m where m.user_id=owner_id and (m.coach_id=c.coach_id or m.coach_id is null))
      then return jsonb_build_object('status','conflict'); end if;
    if p_output->'ui' ? 'forgetSubject' then
      if c.coach_id is null or jsonb_typeof(p_output->'ui'->'forgetSubject') is distinct from 'string'
        or length(trim(p_output->'ui'->>'forgetSubject')) not between 1 and 1000 then return jsonb_build_object('status','invalid'); end if;
      insert into public.user_memories(user_id,coach_id,kind,key,content,confidence,temporality,status,source_message_id,updated_at)
        values(owner_id,c.coach_id,'fact','forgotten-topic:'||p_id,trim(p_output->'ui'->>'forgetSubject'),1,'durable','deleted',t.source_message_id,clock_timestamp());
      update public.user_memories m set status='deleted',updated_at=clock_timestamp() where m.user_id=owner_id
        and (m.coach_id=c.coach_id or m.coach_id is null) and m.status='active'
        and m.id in (select id::uuid from jsonb_array_elements_text(p_output->'ui'->'forgetIds') id);
      p_output:=(p_output #- '{ui,forgetSubject}') #- '{ui,forgetIds}';
    end if;
  $guard$||marker);
  body:=replace(body,'''ui'',p_output->''ui'',''proposal''','''ui'',(p_output->''ui'')-''memoryVersion''-''sourceProof''-''allowCoachRecall'',''proposal''');
  execute body;
  body:=pg_get_functiondef('planner_private.assistant_begin_turn(uuid,uuid,boolean,text,jsonb,text)'::regprocedure);
  if strpos(body,'return result;')=0 then raise exception 'Missing prepared turn return'; end if;
  body:=replace(body,'return result;',$version$
    if result->>'status'='prepared' and p_coach_id is not null then
      result:=result||jsonb_build_object('memoryVersion',(select max(m.updated_at) from public.user_memories m
        where m.user_id=owner_id and (m.coach_id=p_coach_id or m.coach_id is null)));
      result:=result||jsonb_build_object('replyProofs',coalesce((select jsonb_agg(jsonb_build_object(
        'request',x.request_id,'proof',x.coach_source_proof) order by x.sequence) filter(where x.role='assistant')
        from (select m.role,m.request_id,m.coach_source_proof,m.sequence from public.assistant_messages m
          where m.user_id=owner_id and m.conversation_id=p_conversation_id order by m.sequence desc limit 40) x),'[]'::jsonb));
    end if;
    return result;$version$);
  execute body;
end $migration$;
notify pgrst,'reload schema';
