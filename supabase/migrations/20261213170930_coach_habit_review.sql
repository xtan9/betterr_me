-- A phone confirms a server-prepared turn. Replays and date corrections use the same entry identity.
create table planner_private.coach_habit_receipts (
  owner_id uuid not null, turn_id uuid not null, entry_id uuid not null, habit_id uuid not null,
  day date not null, original jsonb not null, applied jsonb not null, created_at timestamptz not null default clock_timestamp(),
  primary key(owner_id,turn_id),
  foreign key(owner_id,turn_id) references public.assistant_turns(user_id,id) on delete cascade
);
create index coach_habit_entry_receipts on planner_private.coach_habit_receipts(owner_id,entry_id,created_at desc);
revoke all on planner_private.coach_habit_receipts from public,anon,authenticated;

create function planner_private.confirm_coach_habit(p_turn uuid) returns text
language plpgsql security definer set search_path='' as $$
declare
  owner_id uuid := auth.uid();
  t public.assistant_turns;
  h public.habits;
  suggestion jsonb;
  op text;
  entry uuid;
  target date;
  previous planner_private.coach_habit_receipts;
  empty_day constant jsonb := '{"completed":false,"skipped":false,"over_limit_confirmed":false,"moments":[]}';
  original jsonb;
  current_day jsonb;
  updated timestamptz;
  proposed jsonb;
begin
  select * into strict t from public.assistant_turns where user_id=owner_id and id=p_turn;
  perform 1 from public.assistant_conversations c where c.user_id=t.user_id and c.id=t.conversation_id for update;
  if exists(select from planner_private.coach_habit_receipts r where r.owner_id=t.user_id and r.turn_id=t.id) then return 'saved'; end if;
  suggestion:=t.response->'ui'->'recordReview';
  if suggestion->>'kind' is distinct from 'habit' or t.created_at < now()-interval '1 day' then return 'changed'; end if;
  if exists(select from public.assistant_messages newer join public.assistant_messages source on source.id=t.source_message_id and source.user_id=t.user_id
    where newer.user_id=t.user_id and newer.conversation_id=t.conversation_id and newer.role='user' and newer.sequence>source.sequence) then return 'changed'; end if;
  entry:=(suggestion->>'entryId')::uuid;
  target:=(suggestion->>'date')::date;
  op:=suggestion->>'action';
  select * into strict h from public.habits where id=(suggestion->>'habitId')::uuid and user_id=t.user_id and status='active' for update;
  if (h.tracking_mode='build') is distinct from (op in ('done','skip')) or op not in ('done','skip','avoided','occurred','urge','closeDay') or h.name<>suggestion->>'name' then return 'changed'; end if;
  select jsonb_build_object('completed',l.completed,'skipped',l.skipped,'over_limit_confirmed',l.over_limit_confirmed,'moments',l.moments),l.updated_at
    into current_day,updated from public.habit_logs l where l.user_id=t.user_id and l.habit_id=h.id and l.logged_date=target for update;
  current_day:=coalesce(current_day,empty_day);
  if updated is distinct from (suggestion->>'dayVersion')::timestamptz then return 'changed'; end if;
  select r.* into previous from planner_private.coach_habit_receipts r where r.owner_id=t.user_id and r.habit_id=h.id and r.entry_id=entry order by r.created_at desc limit 1;
  original:=current_day;
  if found then
    -- Restore the exact prior state only while that edit is still current. Both days commit together.
    if previous.day=target then
      if current_day<>previous.applied then return 'changed'; end if;
      original:=previous.original;
    else
      if not exists(select from public.habit_logs l where l.habit_id=h.id and l.user_id=t.user_id and l.logged_date=previous.day
        and jsonb_build_object('completed',l.completed,'skipped',l.skipped,'over_limit_confirmed',l.over_limit_confirmed,'moments',l.moments)=previous.applied)
        then return 'changed'; end if;
      perform public.save_habit_day(h.id,previous.day,previous.applied,previous.original);
    end if;
  end if;
  proposed:=case when op='done' then original||'{"completed":true,"skipped":false}'::jsonb
    when op='closeDay' then original||jsonb_build_object('completed',suggestion->>'dayOutcome'='met','over_limit_confirmed',suggestion->>'dayOutcome'='over','skipped',false)
    when op='skip' then original||'{"completed":false,"skipped":true}'::jsonb
    else jsonb_set(original,'{moments}',(original->'moments')||jsonb_build_array(jsonb_build_object('id',entry,'kind',op,'time',null))) end;
  if op='occurred' then proposed:=proposed||'{"completed":false,"over_limit_confirmed":false}'::jsonb; end if;
  perform public.save_habit_day(h.id,target,current_day,proposed);
  insert into planner_private.coach_habit_receipts(owner_id,turn_id,entry_id,habit_id,day,original,applied)
    values(t.user_id,t.id,entry,h.id,target,original,proposed);
  return 'saved';
exception when serialization_failure or no_data_found then return 'changed';
end;
$$;
create function public.confirm_coach_habit(p_turn uuid) returns text language sql security invoker set search_path=''
as $$ select planner_private.confirm_coach_habit(p_turn) $$;
revoke all on function planner_private.confirm_coach_habit(uuid),public.confirm_coach_habit(uuid) from public,anon;
grant execute on function planner_private.confirm_coach_habit(uuid),public.confirm_coach_habit(uuid) to authenticated;
