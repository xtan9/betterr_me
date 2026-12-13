-- A working prescription belongs to one scheduled occurrence and template entry.
create table fitness_private.occurrence_targets (
  occurrence_id uuid not null references public.recurring_task_occurrences(id) on delete cascade,
  entry_id uuid not null references public.routine_exercises(id) on delete cascade,
  exercise_id uuid not null references public.exercises(id) on delete cascade,
  template_id uuid not null references public.routines(id) on delete cascade,
  mode text not null, convention text not null, target jsonb not null, version uuid not null default gen_random_uuid(),
  primary key(occurrence_id,entry_id)
);
create index occurrence_targets_entry on fitness_private.occurrence_targets(entry_id);
create table fitness_private.coach_target_receipts(
  turn_id uuid not null,
  owner_id uuid not null references public.profiles(id) on delete cascade, occurrence_id uuid not null, entry_id uuid not null,
  primary key(owner_id,turn_id),foreign key(owner_id,turn_id) references public.assistant_turns(user_id,id) on delete cascade
);
alter table fitness_private.occurrence_targets enable row level security;
alter table fitness_private.coach_target_receipts enable row level security;
revoke all on fitness_private.occurrence_targets,fitness_private.coach_target_receipts from public,anon,authenticated,service_role;

create function fitness_private.target_option(p_occurrence uuid,p_entry uuid) returns jsonb
language sql stable set search_path='' as $$
 with plan as (select planner_private.training_plan(p_occurrence) as value)
 select jsonb_build_object('occurrenceId',p_occurrence,'entryId',e.id,'exerciseId',x.id,'templateId',r.id,
  'position',se.position,'templateVersion',r.version::text,'planVersion',p.value->'version','overrideVersion',o.version,
  'day',p.value->>'plannedDay','title',left(p.value->>'title',200),'name',left(x.name,200),
  'mode',x.exercise_type,'convention',d.value->'definition'->>'convention','before',b.value)
 from plan p join public.routines r on r.id=(p.value->>'templateId')::uuid and r.user_id=auth.uid() and r.archived_at is null
 join public.routine_exercises e on e.routine_id=r.id and e.id=p_entry
 join fitness_private.template_entries se on se.entry_id=e.id and se.targets_resolved
 join public.exercises x on x.id=e.exercise_id and (x.user_id is null or x.user_id=auth.uid()) and x.archived_at is null
 cross join lateral (select fitness_private.template_definition(x.id,r.user_id) as value) d
 left join fitness_private.occurrence_targets o on o.occurrence_id=p_occurrence and o.entry_id=e.id and o.template_id=r.id and o.exercise_id=x.id
  and o.mode=x.exercise_type::text and o.convention=d.value->'definition'->>'convention'
 cross join lateral (select case when o.version is null then coalesce((select jsonb_agg(jsonb_build_object(
  'weightKg',t.weight_kg::text,'reps',t.reps::text,'durationSeconds',t.duration_seconds::text) order by t.position,t.id)
  from fitness_private.template_targets t where t.entry_id=e.id and t.kind='working'),'[]'::jsonb)
  else (select jsonb_agg(jsonb_build_object('weightKg',o.target->>'weightKg','reps',o.target->>'reps','durationSeconds',o.target->>'durationSeconds') order by n)
    from generate_series(1,(o.target->>'sets')::integer) n) end as value) b
 where p.value->>'state' in ('open','extra') and p.value->>'completed'='false' and p.value->>'plannedDay' is not null
 and fitness_private.template_read(r.id)->'startability'->>'ready'='true'
 and d.value->'definition'->>'convention' is not null and jsonb_array_length(b.value)<=30
$$;
revoke all on function fitness_private.target_option(uuid,uuid) from public,anon,authenticated,service_role;

create function fitness_private.coach_target_options(p_exercise text,p_from date,p_day date) returns jsonb
language plpgsql security definer set search_path='' as $$
declare first_day date:=coalesce(p_day,p_from); last_day date:=coalesce(p_day,p_from+27); series uuid; coverage jsonb; choices jsonb;
begin
 if auth.uid() is null or p_from is null or first_day<p_from then return '[]'::jsonb; end if;
 for series in select s.id from public.recurring_task_series s
  join public.planner_routine_schedules r on r.series_id=s.id and r.user_id=s.user_id and r.activity_kind='training'
  where s.user_id=auth.uid() and s.status<>'ended' and exists(
   select from public.routine_exercises e join public.exercises x on x.id=e.exercise_id
   where e.routine_id=r.training_template_id and (x.user_id is null or x.user_id=s.user_id)
   and (x.id::text=p_exercise or x.catalog_key=p_exercise or strpos(lower(x.name),lower(btrim(p_exercise)))>0))
  order by s.id loop
   coverage:=public.recurring_task_lifecycle('ensure-coverage',jsonb_build_object('userId',auth.uid(),'seriesId',series,'range',jsonb_build_object('from',first_day,'to',last_day)));
   if coalesce(coverage->>'status','') not in ('complete','already-applied') then raise exception 'Training plan coverage unavailable'; end if;
 end loop;
 select coalesce(jsonb_agg(option order by option->>'day',option->>'occurrenceId',option->>'entryId'),'[]'::jsonb) into choices from (
  select info.option from public.recurring_task_series s
  join public.planner_routine_schedules schedule on schedule.series_id=s.id and schedule.activity_kind='training'
  join public.recurring_task_occurrences occ on occ.series_id=s.id and occ.state in ('open','extra')
  left join fitness_private.training_occurrence_metadata m on m.occurrence_id=occ.id
  join public.routine_exercises e on e.routine_id=case when m.template_overridden then m.template_id else schedule.training_template_id end
  join public.exercises x on x.id=e.exercise_id and (x.user_id is null or x.user_id=s.user_id)
  cross join lateral (select fitness_private.target_option(occ.id,e.id) as option) info
  where s.user_id=auth.uid() and length(btrim(p_exercise)) between 1 and 180
   and (x.id::text=p_exercise or x.catalog_key=p_exercise or strpos(lower(x.name),lower(btrim(p_exercise)))>0)
   and (info.option->>'day')::date between first_day and last_day
  order by info.option->>'day',occ.id,e.id limit 9
 ) matches;
 return choices;
end $$;
create function public.coach_target_options(p_exercise text,p_from date,p_day date) returns jsonb language sql security invoker set search_path='' as $$select fitness_private.coach_target_options(p_exercise,p_from,p_day)$$;

create function fitness_private.confirm_coach_workout_target(p_turn uuid,p_occurrence uuid,p_entry uuid) returns text
language plpgsql security definer set search_path='' as $$
declare t public.assistant_turns; saved fitness_private.coach_target_receipts; choice jsonb; target jsonb; mode text; current_option jsonb;
begin
 select * into t from public.assistant_turns where id=p_turn and user_id=auth.uid() for update;
 if not found then return 'changed'; end if;
 select * into saved from fitness_private.coach_target_receipts where turn_id=t.id and owner_id=t.user_id;
 if found then return case when (saved.occurrence_id,saved.entry_id)=(p_occurrence,p_entry) then 'saved' else 'changed' end; end if;
 perform 1 from public.assistant_conversations where id=t.conversation_id and user_id=t.user_id for update;
 if t.created_at<now()-interval '1 day' or exists(select from public.assistant_messages newer join public.assistant_messages src on src.id=t.source_message_id
   where newer.user_id=t.user_id and newer.conversation_id=t.conversation_id and newer.role='user' and newer.sequence>src.sequence) then return 'changed'; end if;
 target:=t.response->'ui'->'workoutTarget'->'target';
 select c into choice from jsonb_array_elements(t.response->'ui'->'workoutTarget'->'choices') c
 where c->>'occurrenceId'=p_occurrence::text and c->>'entryId'=p_entry::text;
 if choice is null then return 'changed'; end if;
 perform 1 from public.recurring_task_series s join public.recurring_task_occurrences o on o.series_id=s.id
 where o.id=p_occurrence and s.user_id=t.user_id for update of s,o;
 if not found then return 'changed'; end if;
 perform 1 from public.routines where id=(choice->>'templateId')::uuid and user_id=t.user_id for update;
 current_option:=fitness_private.target_option(p_occurrence,p_entry);
 if current_option is distinct from choice then return 'changed'; end if;
 mode:=choice->>'mode';
 if jsonb_typeof(target) is distinct from 'object' or jsonb_typeof(target->'sets') is distinct from 'number' or target->>'sets' !~ '^([1-9]|[12][0-9]|30)$'
   or exists(select from jsonb_object_keys(target) k where k not in('sets','reps','weightKg','durationSeconds')) then return 'changed'; end if;
 if mode='duration' then
  if target ? 'weightKg' or target ? 'reps' or jsonb_typeof(target->'durationSeconds') is distinct from 'number' or target->>'durationSeconds' !~ '^[1-9][0-9]{0,4}$' or (target->>'durationSeconds')::integer>86400 then return 'changed'; end if;
 else
  if target ? 'durationSeconds' or jsonb_typeof(target->'reps') is distinct from 'number' or target->>'reps' !~ '^[1-9][0-9]{0,4}$' or (target->>'reps')::integer>10000 then return 'changed'; end if;
  if mode='bodyweight_reps' then if target ? 'weightKg' then return 'changed'; end if;
  elsif jsonb_typeof(target->'weightKg') is distinct from 'number' or (target->>'weightKg')::numeric not between 0 and 10000 then return 'changed'; end if;
 end if;
 insert into fitness_private.occurrence_targets(occurrence_id,entry_id,exercise_id,template_id,mode,convention,target)
 values(p_occurrence,p_entry,(choice->>'exerciseId')::uuid,(choice->>'templateId')::uuid,mode,choice->>'convention',target)
 on conflict(occurrence_id,entry_id) do update set exercise_id=excluded.exercise_id,template_id=excluded.template_id,mode=excluded.mode,convention=excluded.convention,target=excluded.target,version=gen_random_uuid();
 insert into fitness_private.coach_target_receipts values(p_turn,t.user_id,p_occurrence,p_entry);
 return 'saved';
end $$;
create function public.confirm_coach_workout_target(p_turn uuid,p_occurrence uuid,p_entry uuid) returns text language sql security invoker set search_path='' as $$select fitness_private.confirm_coach_workout_target(p_turn,p_occurrence,p_entry)$$;

create function fitness_private.read_occurrence_targets(p_ids uuid[]) returns jsonb language sql stable security definer set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('occurrenceId',o.occurrence_id,'entryId',o.entry_id,'exerciseId',e.exercise_id,'templateId',r.id,'templateVersion',r.version::text,'mode',o.mode,'convention',o.convention,'target',o.target) order by o.occurrence_id,o.entry_id),'[]'::jsonb)
 from fitness_private.occurrence_targets o join public.routines r on r.id=o.template_id and r.user_id=auth.uid()
 join public.routine_exercises e on e.id=o.entry_id and e.routine_id=r.id and e.exercise_id=o.exercise_id
 cross join lateral (select planner_private.training_plan(o.occurrence_id) as plan,fitness_private.template_definition(o.exercise_id,r.user_id) as d) ctx
 where cardinality(p_ids)<=100 and o.occurrence_id=any(p_ids) and ctx.plan->>'templateId'=r.id::text and ctx.d->'definition'->>'convention'=o.convention and ctx.d->'definition'->>'mode'=o.mode
$$;
create function public.read_occurrence_targets(p_ids uuid[]) returns jsonb language sql security invoker set search_path='' as $$select fitness_private.read_occurrence_targets(p_ids)$$;

revoke all on function fitness_private.coach_target_options(text,date,date),public.coach_target_options(text,date,date),fitness_private.confirm_coach_workout_target(uuid,uuid,uuid),public.confirm_coach_workout_target(uuid,uuid,uuid),fitness_private.read_occurrence_targets(uuid[]),public.read_occurrence_targets(uuid[]) from public,anon,service_role;
grant execute on function fitness_private.coach_target_options(text,date,date),public.coach_target_options(text,date,date),fitness_private.confirm_coach_workout_target(uuid,uuid,uuid),public.confirm_coach_workout_target(uuid,uuid,uuid),fitness_private.read_occurrence_targets(uuid[]),public.read_occurrence_targets(uuid[]) to authenticated;

create function fitness_private.coach_target_receipt(p_turn uuid) returns jsonb language sql stable security definer set search_path='' as $$
 select jsonb_build_object('occurrenceId',occurrence_id,'entryId',entry_id) from fitness_private.coach_target_receipts where owner_id=auth.uid() and turn_id=p_turn
$$;
create function public.coach_target_receipt(p_turn uuid) returns jsonb language sql security invoker set search_path='' as $$select fitness_private.coach_target_receipt(p_turn)$$;
revoke all on function public.coach_target_receipt(uuid),fitness_private.coach_target_receipt(uuid) from public,anon,service_role;
grant execute on function public.coach_target_receipt(uuid),fitness_private.coach_target_receipt(uuid) to authenticated;
