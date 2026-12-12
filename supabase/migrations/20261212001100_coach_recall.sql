-- User-authored messages can be recalled from existing coach conversations.
-- Previously generated replies do not carry reliable provider-data provenance.
alter table public.assistant_messages add column coach_recallable boolean not null default false;
alter table public.assistant_messages add column coach_source_proof text;
create index assistant_messages_owner_time on public.assistant_messages(user_id,created_at desc,sequence desc);

create function planner_private.coach_recall(p_coach text,p_terms text[],p_start timestamptz,p_end timestamptz,p_exclude uuid,p_offset integer)
returns table(id uuid,conversation_id uuid,sequence bigint,role text,content text,created_at timestamptz,request_id uuid,coach_source_proof text)
language sql stable security definer set search_path='' as $$
  with terms as (
    select distinct lower(trim(v)) as term from unnest(p_terms) v
    where length(trim(v)) between 1 and 100 limit 16
  ), matches as (
    select m.*, (select count(*) from terms t where strpos(lower(m.content),t.term)>0) as relevance
    from public.assistant_messages m
    join public.assistant_conversations c on c.id=m.conversation_id and c.user_id=m.user_id
    where m.user_id=(select auth.uid()) and c.coach_id=p_coach and p_coach in ('training','planning')
      and (m.role='user' or m.coach_recallable)
      and (p_exclude is null or m.sequence < (select anchor.sequence from public.assistant_turns t
        join public.assistant_messages anchor on anchor.id=t.source_message_id and anchor.user_id=t.user_id
        where t.id=p_exclude and t.user_id=m.user_id))
      and (p_start is null or m.created_at>=p_start) and (p_end is null or m.created_at<p_end)
      and not exists (
        select 1 from public.user_memories forgotten
        join public.assistant_messages original on original.id=forgotten.source_message_id
        where forgotten.user_id=m.user_id and forgotten.status='deleted'
          and (forgotten.coach_id=p_coach or forgotten.coach_id is null)
          and (m.id=original.id or m.request_id=original.request_id or lower(trim(m.content))=lower(trim(original.content))))
  )
  select m.id,m.conversation_id,m.sequence,m.role,m.content,m.created_at,m.request_id,m.coach_source_proof
  from matches m where relevance>0 or not exists (select 1 from terms)
  order by relevance desc,m.sequence desc limit 9 offset greatest(0,p_offset)
$$;
create function public.coach_recall(p_coach text,p_terms text[],p_start timestamptz,p_end timestamptz,p_exclude uuid,p_offset integer)
returns table(id uuid,conversation_id uuid,sequence bigint,role text,content text,created_at timestamptz,request_id uuid,coach_source_proof text)
language sql stable security invoker set search_path='' as $$
 select * from planner_private.coach_recall(p_coach,p_terms,p_start,p_end,p_exclude,p_offset)
$$;
revoke all on function planner_private.coach_recall(text,text[],timestamptz,timestamptz,uuid,integer),
 public.coach_recall(text,text[],timestamptz,timestamptz,uuid,integer) from public,anon;
grant execute on function planner_private.coach_recall(text,text[],timestamptz,timestamptz,uuid,integer),
 public.coach_recall(text,text[],timestamptz,timestamptz,uuid,integer) to authenticated;

-- A source opens at the exact recorded message. Adjacent messages are for the
-- owner's explicit reading request, including replies from older app versions.
create function public.coach_memory_source(p_coach text,p_message uuid)
returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('conversationId',c.id,'title',c.title,'messageId',m.id,'sequence',m.sequence,
   'messages',coalesce((select jsonb_agg(to_jsonb(context) order by sequence) from (
     (select id,role,content,created_at,sequence from public.assistant_messages
      where user_id=m.user_id and conversation_id=c.id and sequence<=m.sequence order by sequence desc limit 4)
     union all
     (select id,role,content,created_at,sequence from public.assistant_messages
      where user_id=m.user_id and conversation_id=c.id and sequence>m.sequence order by sequence limit 3)
   ) context),'[]'::jsonb))
 from public.assistant_messages m join public.assistant_conversations c on c.id=m.conversation_id and c.user_id=m.user_id
 where m.id=p_message and m.user_id=(select auth.uid()) and c.coach_id=p_coach and p_coach in ('training','planning')
$$;
revoke all on function public.coach_memory_source(text,uuid) from public,anon;
grant execute on function public.coach_memory_source(text,uuid) to authenticated;
notify pgrst,'reload schema';
