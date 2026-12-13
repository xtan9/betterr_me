-- Extend existing habit identities and daily completions without rewriting their history.
alter table public.habits
  add column tracking_mode text not null default 'build' check (tracking_mode in ('build','reduce','quit')),
  add column day_period text check (day_period in ('morning','afternoon','evening')),
  add column occurrence_limit integer,
  add column alternative_action text,
  add column tracking_start date,
  add constraint habits_occurrence_limit check
    ((tracking_mode = 'reduce' and occurrence_limit is not null and occurrence_limit between 1 and 100)
      or (tracking_mode <> 'reduce' and occurrence_limit is null));

alter table public.habit_logs
  add column skipped boolean not null default false,
  add column moments jsonb not null default '[]'::jsonb check (jsonb_typeof(moments) = 'array');

-- Compare the day the person edited under the existing per-habit completion lock.
-- Exact replays can succeed after a lost response; another editor's day cannot be overwritten.
create function public.save_habit_day(p_habit uuid, p_day date, p_expected jsonb, p_next jsonb)
returns void language plpgsql security invoker set search_path = '' as $$
declare
  owner_id uuid := (select auth.uid());
  habit public.habits%rowtype;
  actual jsonb;
  today date;
  met boolean := (p_next->>'completed')::boolean;
  skip boolean := (p_next->>'skipped')::boolean;
  entries jsonb := p_next->'moments';
  occurrences integer;
begin
  select * into strict habit from public.habits where id=p_habit and user_id=owner_id for update;
  select (now() at time zone coalesce(timezone,'UTC'))::date into strict today from public.profiles where id=owner_id;
  if habit.status <> 'active' or p_day is null or p_day > today or p_day < coalesce(habit.tracking_start,(habit.created_at at time zone
    (select coalesce(timezone,'UTC') from public.profiles where id=owner_id))::date) then
    raise exception 'Habit day is unavailable';
  end if;
  select jsonb_build_object('completed',completed,'skipped',skipped,'moments',moments) into actual
    from public.habit_logs where habit_id=p_habit and user_id=owner_id and logged_date=p_day for update;
  actual := coalesce(actual,'{"completed":false,"skipped":false,"moments":[]}'::jsonb);
  if actual=p_next then return; end if;
  if actual is distinct from p_expected then raise exception 'Habit day changed' using errcode='40001'; end if;
  if met is null or skip is null or jsonb_typeof(entries) is distinct from 'array' then raise exception 'Invalid habit day'; end if;
  if exists(select from jsonb_array_elements(entries) m where jsonb_typeof(m) <> 'object'
    or coalesce(m->>'kind','') not in ('urge','avoided','occurred') or coalesce(m->>'id','')=''
    or (m->'time' is distinct from 'null'::jsonb and coalesce(m->>'time','') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'))
    or (select count(distinct m->>'id') from jsonb_array_elements(entries) m) <> jsonb_array_length(entries) then raise exception 'Invalid habit moments'; end if;
  select count(*) into occurrences from jsonb_array_elements(entries) m where m->>'kind'='occurred';
  if (skip and (met or habit.tracking_mode <> 'build')) or (habit.tracking_mode='build' and jsonb_array_length(entries)>0)
    or (met and occurrences > coalesce(habit.occurrence_limit,0)) then raise exception 'Invalid habit result'; end if;

  perform public.set_habit_completion_atomically(p_habit,owner_id,p_day,met,today);
  update public.habit_logs set skipped=skip,moments=entries where habit_id=p_habit and user_id=owner_id and logged_date=p_day;
end;
$$;
revoke all on function public.save_habit_day(uuid,date,jsonb,jsonb) from public, anon;
grant execute on function public.save_habit_day(uuid,date,jsonb,jsonb) to authenticated;
