alter table public.user_memories add column user_edited_at timestamptz;
create function planner_private.change_coach_memory(p_coach text,p_id uuid,p_version timestamptz,p_action text,p_content text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare owner_id uuid:=auth.uid(); item public.user_memories;
begin
  if owner_id is null or p_coach not in ('training','planning') or p_coach is null then
    return jsonb_build_object('status','not-found');
  end if;
  if p_version is null or p_action is null or p_action not in ('edit','forget')
     or (p_action='edit' and coalesce(length(trim(p_content)),0) not between 1 and 1000)
     or (p_action='forget' and p_content is not null) then return jsonb_build_object('status','invalid'); end if;
  perform pg_advisory_xact_lock(hashtextextended(owner_id::text||':assistant',0));
  select * into item from public.user_memories where user_id=owner_id and id=p_id and (coach_id=p_coach or coach_id is null) for update;
  if not found then return jsonb_build_object('status','not-found'); end if;
  if item.status='deleted' and p_action='forget' then return jsonb_build_object('status','complete'); end if;
  if item.status='active' and p_action='edit' and item.content=trim(p_content) then return jsonb_build_object('status','complete'); end if;
  if item.status<>'active' or item.updated_at<>p_version then return jsonb_build_object('status','conflict'); end if;
  if p_action='forget' then
    update public.user_memories set status='deleted',updated_at=clock_timestamp()
      where user_id=owner_id and coach_id is not distinct from item.coach_id and key=item.key and temporality=item.temporality and status<>'deleted';
  else
    -- Keep the reviewed version, its original authorship and its source.
    insert into public.user_memories(user_id,coach_id,kind,key,content,confidence,status,temporality,
      source_message_id,effective_from,effective_until,created_at,updated_at,user_edited_at)
    values(item.user_id,item.coach_id,item.kind,item.key,item.content,item.confidence,'superseded',item.temporality,
      item.source_message_id,item.effective_from,item.effective_until,item.created_at,item.updated_at,item.user_edited_at);
    update public.user_memories set content=trim(p_content),confidence=1,user_edited_at=statement_timestamp(),
      updated_at=clock_timestamp() where id=item.id;
  end if;
  return jsonb_build_object('status','complete');
end $$;
create function public.change_coach_memory(p_coach text,p_id uuid,p_version timestamptz,p_action text,p_content text)
returns jsonb language sql security invoker set search_path='' as $$
 select planner_private.change_coach_memory(p_coach,p_id,p_version,p_action,p_content)
$$;
revoke all on function planner_private.change_coach_memory(text,uuid,timestamptz,text,text),
 public.change_coach_memory(text,uuid,timestamptz,text,text) from public,anon;
grant execute on function planner_private.change_coach_memory(text,uuid,timestamptz,text,text),
 public.change_coach_memory(text,uuid,timestamptz,text,text) to authenticated;

-- A tombstone protects all versions of the same preference. Both commands use
-- the same owner lock as turn finalization, including a retry on another device.
do $migration$
declare body text:=pg_get_functiondef('planner_private.assistant_finish_turn(uuid,text,jsonb)'::regprocedure);
  marker text:='if replacement is not null and replacement<>''null''::jsonb then';
  removal text:='update public.user_memories set status=''superseded'',updated_at=now() where id=old.id;';
begin
  if strpos(body,marker)=0 or strpos(body,removal)=0 then raise exception 'Missing memory update contract'; end if;
  body:=replace(body,removal,$replacement$
    if m->>'operation'='supersede' and (replacement is null or replacement='null'::jsonb) then
      update public.user_memories set status='deleted',updated_at=clock_timestamp()
        where user_id=owner_id and coach_id is not distinct from old.coach_id and key=old.key and temporality=old.temporality;
    else
      update public.user_memories set status='superseded',updated_at=now() where id=old.id;
    end if;$replacement$);
  body:=replace(body,marker,marker||$guard$
    if exists(select 1 from public.user_memories f where f.user_id=owner_id and f.status='deleted'
      and (f.coach_id is null or f.coach_id=c.coach_id) and f.key=replacement->>'key' and f.temporality=replacement->>'temporality' and lower(trim(f.content))=lower(trim(replacement->>'content'))) then continue; end if;
  $guard$);
  body:=replace(body,'and coach_id is not distinct from c.coach_id and status=''active'' for update;',
    'and (coach_id is not distinct from c.coach_id or (coach_id is null and m->>''operation''=''supersede'' and m->''replacement''=''null''::jsonb)) and status=''active'' for update;');
  execute body;
end $migration$;
notify pgrst,'reload schema';

create function public.coach_memory_profile(p_coach text,p_offset integer)
returns table(id uuid,coach_id text,content text,temporality text,effective_until timestamptz,updated_at timestamptz,user_edited_at timestamptz,source_message_id uuid)
language sql stable security invoker set search_path='' as $$
  select m.id,m.coach_id,m.content,m.temporality,m.effective_until,m.updated_at,m.user_edited_at,
    case when src.coach_id=p_coach then m.source_message_id end
  from planner_private.coach_memory_list(p_coach) m
  left join public.assistant_messages msg on msg.id=m.source_message_id and msg.user_id=m.user_id
  left join public.assistant_conversations src on src.id=msg.conversation_id and src.user_id=m.user_id
  where m.effective_until is null or m.effective_until>now()
  order by m.updated_at desc,m.id limit 30 offset greatest(p_offset,0)
$$;
revoke all on function public.coach_memory_profile(text,integer) from public,anon;
grant execute on function public.coach_memory_profile(text,integer) to authenticated;

create function planner_private.forget_coach_memory(p_coach text,p_id uuid,p_version timestamptz,p_copies jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare owner_id uuid:=auth.uid(); receipt jsonb;
begin
  if owner_id is null or p_coach is null or p_coach not in ('training','planning') then
    return jsonb_build_object('status','not-found'); end if;
  perform pg_advisory_xact_lock(hashtextextended(owner_id::text||':assistant',0));
  if exists(select 1 from public.user_memories m where m.user_id=owner_id and m.id=p_id
    and (m.coach_id=p_coach or m.coach_id is null) and m.status='deleted') then
    return jsonb_build_object('status','complete'); end if;
  if exists(select 1 from jsonb_to_recordset(p_copies) as copy(id uuid,version timestamptz)
    left join public.user_memories m on m.id=copy.id and m.user_id=owner_id and (m.coach_id=p_coach or m.coach_id is null)
    where m.id is null or m.updated_at is distinct from copy.version or m.status<>'active') then
    return jsonb_build_object('status','conflict'); end if;
  receipt:=planner_private.change_coach_memory(p_coach,p_id,p_version,'forget',null);
  if receipt->>'status'='complete' then
    update public.user_memories m set status='deleted',updated_at=clock_timestamp() where m.user_id=owner_id
      and (m.coach_id=p_coach or m.coach_id is null) and m.status='active'
      and m.id in(select copy.id from jsonb_to_recordset(p_copies) as copy(id uuid));
  end if;
  return receipt;
end $$;
create function public.forget_coach_memory(p_coach text,p_id uuid,p_version timestamptz,p_copies jsonb)
returns jsonb language sql security invoker set search_path='' as $$
 select planner_private.forget_coach_memory(p_coach,p_id,p_version,p_copies)
$$;
revoke all on function planner_private.forget_coach_memory(text,uuid,timestamptz,jsonb),public.forget_coach_memory(text,uuid,timestamptz,jsonb) from public,anon;
grant execute on function planner_private.forget_coach_memory(text,uuid,timestamptz,jsonb),public.forget_coach_memory(text,uuid,timestamptz,jsonb) to authenticated;
