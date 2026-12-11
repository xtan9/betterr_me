alter table public.assistant_conversations
  add column coach_id text check (coach_id in ('training','planning'));

create index assistant_coach_recent
  on public.assistant_conversations(user_id,coach_id,last_message_at desc);

-- Share the preparation lock and transaction with the original turn procedure.
-- A retried first message must keep its original identity and coaching role.
create function planner_private.assistant_begin_turn(
  p_id uuid, p_conversation_id uuid, p_new boolean, p_fingerprint text, p_messages jsonb, p_coach_id text
) returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare
  owner_id uuid := auth.uid();
  existing_role text;
  existed boolean;
  result jsonb;
begin
  if owner_id is null then return jsonb_build_object('status','not-found'); end if;
  if p_coach_id is not null and p_coach_id not in ('training','planning') then
    return jsonb_build_object('status','invalid');
  end if;
  perform pg_advisory_xact_lock(hashtextextended(owner_id::text||':assistant',0));
  select coach_id into existing_role from public.assistant_conversations
    where user_id=owner_id and id=p_conversation_id;
  existed := found;
  if existed and existing_role is distinct from p_coach_id then
    return jsonb_build_object('status','conflict');
  end if;
  result := planner_private.assistant_begin_turn(p_id,p_conversation_id,p_new,p_fingerprint,p_messages);
  if p_coach_id is not null and not existed and result->>'status'='prepared' then
    update public.assistant_conversations set coach_id=p_coach_id
      where id=p_conversation_id and user_id=owner_id;
  end if;
  return result;
end $$;

create function public.assistant_begin_turn(
  p_id uuid, p_conversation_id uuid, p_new boolean, p_fingerprint text, p_messages jsonb, p_coach_id text
) returns jsonb language sql security invoker set search_path=pg_catalog as $$
  select planner_private.assistant_begin_turn(p_id,p_conversation_id,p_new,p_fingerprint,p_messages,p_coach_id)
$$;
revoke all on function planner_private.assistant_begin_turn(uuid,uuid,boolean,text,jsonb,text),
  public.assistant_begin_turn(uuid,uuid,boolean,text,jsonb,text) from public,anon;
grant execute on function planner_private.assistant_begin_turn(uuid,uuid,boolean,text,jsonb,text),
  public.assistant_begin_turn(uuid,uuid,boolean,text,jsonb,text) to authenticated;
-- Requests from earlier clients retain the unassigned Assistant namespace.
create or replace function public.assistant_begin_turn(
  p_id uuid, p_conversation_id uuid, p_new boolean, p_fingerprint text, p_messages jsonb
) returns jsonb language sql security invoker set search_path=pg_catalog as $$
  select planner_private.assistant_begin_turn(p_id,p_conversation_id,p_new,p_fingerprint,p_messages,null)
$$;
notify pgrst,'reload schema';
