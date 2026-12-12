-- Existing account memories retain their shared visibility. New writes inherit the
-- persisted conversation's owner and coach, including requests from older clients.
alter table public.user_memories add column coach_id text check (coach_id in ('training','planning'));
drop index public.assistant_active_memory_key;
create unique index assistant_active_memory_key on public.user_memories(user_id,key,temporality,coach_id)
  nulls not distinct where status='active';
create policy shared_memories_for_unscoped_readers on public.user_memories as restrictive
  for select to authenticated using (coach_id is null);

create function planner_private.coach_memory_list(p_coach text)
returns setof public.user_memories language sql stable security definer set search_path='' as $$
  select m.* from public.user_memories m
  where m.user_id=(select auth.uid()) and p_coach in ('training','planning')
    and (m.coach_id=p_coach or m.coach_id is null) and m.status='active'
  order by m.updated_at desc,m.id
$$;
create function public.coach_memory_list(p_coach text)
returns setof public.user_memories language sql stable security invoker set search_path='' as $$
  select * from planner_private.coach_memory_list(p_coach)
$$;
revoke all on function planner_private.coach_memory_list(text), public.coach_memory_list(text) from public,anon;
grant execute on function planner_private.coach_memory_list(text), public.coach_memory_list(text) to authenticated;

-- Keep the established atomic turn/write contract. Fail the migration if its
-- prerequisites changed instead of silently leaving an unscoped mutation.
do $migration$
declare
  body text:=pg_get_functiondef('planner_private.assistant_finish_turn(uuid,text,jsonb)'::regprocedure);
  pair text[];
begin
  foreach pair slice 1 in array array[
    array['and user_id=owner_id and status=''active'' for update;',
          'and user_id=owner_id and coach_id is not distinct from c.coach_id and status=''active'' for update;'],
    array['where user_id=owner_id and key=replacement->>''key''',
          'where user_id=owner_id and coach_id is not distinct from c.coach_id and key=replacement->>''key'''],
    array['insert into public.user_memories(user_id,kind,key,content,confidence,temporality,source_message_id,effective_until)',
          'insert into public.user_memories(user_id,coach_id,kind,key,content,confidence,temporality,source_message_id,effective_until)'],
    array['values(owner_id,replacement->>''kind''','values(owner_id,c.coach_id,replacement->>''kind''']
  ] loop
    if strpos(body,pair[1])=0 then raise exception 'Unexpected assistant memory write contract'; end if;
    body:=replace(body,pair[1],pair[2]);
  end loop;
  execute body;
end $migration$;
notify pgrst,'reload schema';
