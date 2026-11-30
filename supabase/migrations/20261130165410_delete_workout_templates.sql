alter table public.routines add column deleted_at timestamptz;

create or replace function fitness_private.read_templates(p_id uuid,p_after uuid) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare owner uuid:=auth.uid(); content jsonb; rows jsonb; next_id uuid;
begin
 if owner is null then return jsonb_build_object('status','unauthenticated'); end if;
 if not (select ready from fitness_private.template_rollout where singleton) then return jsonb_build_object('status','not_ready'); end if;
 if p_id is not null then
  select fitness_private.template_dto(r.id) into content from public.routines r where r.id=p_id and r.user_id=owner and r.deleted_at is null;
  if content is null then return jsonb_build_object('status','not_found'); end if;
  return jsonb_build_object('status','available')||fitness_private.template_read(p_id);
 end if;
 select coalesce(jsonb_agg(fitness_private.template_read(id) order by id),'[]') into rows from (select id from public.routines where user_id=owner and deleted_at is null and (p_after is null or id>p_after) order by id limit 100) page;
 if jsonb_array_length(rows)=100 and exists(select 1 from public.routines where user_id=owner and deleted_at is null and id>(rows->99->'template'->>'id')::uuid) then next_id:=(rows->99->'template'->>'id')::uuid; end if;
 return jsonb_build_object('status','available','protocolVersion',1,'templates',rows,'nextCursor',next_id);
end $$;

create or replace function fitness_private.execute_template_command(p_request jsonb) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare owner uuid:=auth.uid(); command_id uuid; command jsonb; kind text; template_id uuid; expected bigint;
 previous public.train_template_command_outcomes; receipt jsonb; rejection jsonb; saved public.routines; code text;
 entry jsonb; change jsonb; ordinal bigint:=0;
begin
 if owner is null then return jsonb_build_object('status','unauthenticated'); end if;
 if not coalesce(fitness_private.exact_keys(p_request,array['protocolVersion','operationId','command']),false)
  or not fitness_private.template_uuid(p_request->'operationId') or jsonb_typeof(p_request->'command') is distinct from 'object' then return jsonb_build_object('status','invalid_request'); end if;
 if p_request->'protocolVersion' is distinct from '1'::jsonb then return jsonb_build_object('status','unsupported_version'); end if;
 command_id:=(p_request->>'operationId')::uuid; command:=p_request->'command'; kind:=command->>'kind';
 perform pg_advisory_xact_lock(hashtextextended(owner::text||':train:template:'||command_id::text,0));
 select * into previous from public.train_template_command_outcomes o where o.owner_id=owner and o.operation_id=command_id;
 if found then
  if previous.request is distinct from p_request then return jsonb_build_object('status','operation_conflict'); end if;
  return case when previous.receipt is not null then jsonb_build_object('status','accepted','receipt',previous.receipt) else jsonb_build_object('status',previous.rejection->>'code','rejection',previous.rejection) end;
 end if;
 if not (select ready from fitness_private.template_rollout where singleton) then return jsonb_build_object('status','not_ready'); end if;
 if kind='create' then
  if not coalesce(fitness_private.exact_keys(command,array['kind','name','notes','entries']),false) or jsonb_typeof(command->'entries') is distinct from 'array' then return jsonb_build_object('status','invalid_request'); end if;
  if exists(select 1 from jsonb_array_elements(command->'entries') e where not fitness_private.valid_template_entry_shape(e)) then return jsonb_build_object('status','invalid_request'); end if;
  template_id:=command_id;
 elsif kind='save-workout-as-template' then
  if not coalesce(fitness_private.exact_keys(command,array['kind','workoutId','name']),false) or not fitness_private.template_uuid(command->'workoutId') then return jsonb_build_object('status','invalid_request'); end if;
  template_id:=command_id;
 elsif kind in('edit','archive','restore','delete') then
  if not coalesce(fitness_private.exact_keys(command,case kind when 'edit' then array['kind','templateId','expectedVersion','changes'] else array['kind','templateId','expectedVersion'] end),false)
   or not fitness_private.template_uuid(command->'templateId') or jsonb_typeof(command->'expectedVersion') is distinct from 'string'
   or command->>'expectedVersion' !~ '^[1-9][0-9]{0,18}$' then return jsonb_build_object('status','invalid_request'); end if;
  if (command->>'expectedVersion')::numeric>9223372036854775807 then return jsonb_build_object('status','invalid_request'); end if;
  expected:=(command->>'expectedVersion')::bigint; template_id:=(command->>'templateId')::uuid;
  if kind='edit' then
   if jsonb_typeof(command->'changes') is distinct from 'array' or command->'changes'='[]'::jsonb then return jsonb_build_object('status','invalid_request'); end if;
   if exists(select 1 from jsonb_array_elements(command->'changes') c where not fitness_private.valid_template_change_shape(c)) then return jsonb_build_object('status','invalid_request'); end if;
  end if;
 else return jsonb_build_object('status','invalid_request'); end if;
 if kind not in('create','save-workout-as-template') then
  select * into saved from public.routines r where r.id=template_id and r.user_id=owner for update;
  if not found or saved.deleted_at is not null then code:='not_found'; elsif saved.version<>expected then code:='version_conflict'; end if;
 end if;
 if code is null then
  begin
   if kind='create' then
    if not fitness_private.valid_exercise_metadata(jsonb_build_object('name',command->'name')) or jsonb_typeof(command->'notes') not in('string','null') or fitness_private.template_text_length(command->>'notes')>2000 then raise invalid_parameter_value using message='Invalid template metadata'; end if;
    insert into public.routines(id,user_id,name,notes) values(template_id,owner,command->>'name',command->>'notes');
    for entry in select value from jsonb_array_elements(command->'entries') loop
     perform fitness_private.insert_template_entry(template_id,owner,entry,ordinal); ordinal:=ordinal+1;
    end loop;
   elsif kind='save-workout-as-template' then
    if not fitness_private.save_workout_template(template_id,owner,(command->>'workoutId')::uuid,command->>'name') then code:='not_found'; end if;
   elsif kind='edit' then
    for change in select value from jsonb_array_elements(command->'changes') loop
     perform fitness_private.apply_template_change(template_id,owner,change);
    end loop;
    if exists(select 1 from public.routine_exercises e join fitness_private.template_entries s on s.entry_id=e.id where e.routine_id=template_id and s.targets_resolved
      and (select count(*) from fitness_private.template_targets t where t.entry_id=e.id) not between 1 and 20) then raise invalid_parameter_value using message='Invalid target count'; end if;
    -- A valid no-op is still a new accepted content command.
    update public.routines set version=version where id=template_id;
   elsif kind='delete' then
    -- Retain the identity referenced by recorded workouts, including offline uploads.
    -- Legacy selectors require archived_at IS NULL to attach new plans.
    update public.routines set deleted_at=clock_timestamp(), archived_at=coalesce(archived_at,clock_timestamp()) where id=template_id;
   else update public.routines set archived_at=case kind when 'archive' then coalesce(archived_at,clock_timestamp()) else null end where id=template_id;
   end if;
   if code is null and not fitness_private.valid_template_content(fitness_private.template_dto(template_id)) then raise invalid_parameter_value using message='Invalid template identity graph'; end if;
  exception when unique_violation then code:='identity_conflict';
   when invalid_parameter_value or check_violation or numeric_value_out_of_range or invalid_text_representation or foreign_key_violation then code:='invalid_template';
  end;
 end if;
 if code is not null then
  rejection:=jsonb_build_object('operationId',command_id,'operation',kind,'ownerId',owner,'templateId',template_id,'rejectedAt',clock_timestamp(),'code',code);
  if code='version_conflict' then rejection:=rejection||jsonb_build_object('current',fitness_private.template_dto(template_id)); end if;
  insert into public.train_template_command_outcomes values(owner,command_id,p_request,null,rejection);
  return jsonb_build_object('status',code,'rejection',rejection);
 end if;
 receipt:=jsonb_build_object('operationId',command_id,'operation',kind,'ownerId',owner,'templateId',template_id,'acceptedAt',clock_timestamp(),'template',fitness_private.template_dto(template_id));
 insert into public.train_template_command_outcomes values(owner,command_id,p_request,receipt,null);
 return jsonb_build_object('status','accepted','receipt',receipt);
end $$;

create or replace function fitness_private.start_template_workout(p_owner uuid,p_template uuid) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare source public.routines; entry record; target fitness_private.template_targets; definition public.exercises;
 workout public.workouts; workout_entry public.workout_exercises; entries jsonb:='[]'; ordinal integer:=0; set_number integer;
 load numeric; repetitions bigint; duration integer; distance numeric;
begin
 if auth.uid() is null or auth.uid() is distinct from p_owner then return jsonb_build_object('status','unauthenticated'); end if;
 if not (select ready from fitness_private.template_rollout where singleton) then return jsonb_build_object('status','not_ready'); end if;
 select * into source from public.routines where id=p_template and user_id=p_owner for update;
 if not found or source.deleted_at is not null then return jsonb_build_object('status','not_found'); end if;
 if not fitness_private.valid_exercise_metadata(jsonb_build_object('name',source.name))
  or fitness_private.template_text_length(source.notes)>2000 then return jsonb_build_object('status','invalid_source'); end if;
 insert into public.workouts(user_id,title,status,started_at,routine_id) values(p_owner,source.name,'in_progress',clock_timestamp(),source.id) returning * into workout;
 for entry in select e.*,s.position,s.targets_resolved from public.routine_exercises e join fitness_private.template_entries s on s.entry_id=e.id where e.routine_id=source.id order by s.position,e.id loop
  select * into definition from public.exercises where id=entry.exercise_id and (user_id is null and not is_custom or user_id=p_owner and is_custom) for share;
  if not found or not entry.targets_resolved or fitness_private.template_text_length(entry.notes)>2000
   or entry.rest_timer_seconds not between 0 and 600
   or (select count(*) from fitness_private.template_targets where entry_id=entry.id) not between 1 and 20 then raise invalid_parameter_value using message='Invalid source target'; end if;
  insert into public.workout_exercises(workout_id,exercise_id,sort_order,notes,rest_timer_seconds)
  values(workout.id,entry.exercise_id,ordinal,entry.notes,entry.rest_timer_seconds) returning * into workout_entry;
  ordinal:=ordinal+1; set_number:=0;
  for target in select * from fitness_private.template_targets where entry_id=entry.id order by position,id loop
   load:=null; repetitions:=null; duration:=null; distance:=null;
   if definition.exercise_type in('weight_reps','weighted_bodyweight','assisted_bodyweight','duration_weight','weight_distance') then load:=target.weight_kg; end if;
   if definition.exercise_type in('weight_reps','bodyweight_reps','weighted_bodyweight','assisted_bodyweight') then repetitions:=target.reps; end if;
   if definition.exercise_type in('duration','duration_weight','distance_duration') then duration:=target.duration_seconds; end if;
   if definition.exercise_type in('distance_duration','weight_distance') then distance:=target.distance_meters; end if;
   if fitness_private.template_value_reason(load::text,'weightKg') is not null
    or fitness_private.template_value_reason(repetitions::text,'reps') is not null
    or fitness_private.template_value_reason(duration::text,'durationSeconds') is not null
    or distance is not null and (distance<0 or distance>999999.99 or fitness_private.template_value_reason(distance::text,'weightKg') is not null) then raise invalid_parameter_value using message='Invalid source measurement'; end if;
   set_number:=set_number+1;
   insert into public.workout_sets(workout_exercise_id,set_number,set_type,weight_kg,reps,duration_seconds,distance_meters,is_completed,rpe)
   values(workout_entry.id,set_number,case target.kind when 'warmup' then 'warmup' else 'normal' end,load,repetitions,duration,distance,false,null);
  end loop;
  entries:=entries||jsonb_build_object('id',workout_entry.id,'workout_id',workout_entry.workout_id,'exercise_id',workout_entry.exercise_id,
   'sort_order',workout_entry.sort_order,'notes',workout_entry.notes,'rest_timer_seconds',workout_entry.rest_timer_seconds,'created_at',workout_entry.created_at,
   'exercise',to_jsonb(definition),'sets',(select jsonb_agg(to_jsonb(s) order by s.set_number) from public.workout_sets s where s.workout_exercise_id=workout_entry.id));
 end loop;
 update public.routines set last_performed_at=workout.started_at where id=source.id;
 return jsonb_build_object('status','started','workout',to_jsonb(workout)||jsonb_build_object('exercises',entries));
exception when unique_violation then return jsonb_build_object('status','conflict');
 when invalid_parameter_value or check_violation or numeric_value_out_of_range then return jsonb_build_object('status','invalid_source');
end $$;

-- Scheduled plans may retain a legacy archived template, but cannot attach a deleted one.
create or replace function planner_private.routine_before_anytime_command(p_request jsonb) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare owner uuid:=auth.uid(); operation uuid; template uuid; prior public.planner_command_receipts; result jsonb; source uuid; before_selection jsonb;
begin
 if not p_request ? 'trainingTemplateId' then return planner_private.routine_before_training_template_command(p_request); end if;
 if owner is null then return jsonb_build_object('status','not-found'); end if;
 if p_request->>'operation' not in ('create','edit') or jsonb_typeof(p_request->'trainingTemplateId') not in ('string','null') then return jsonb_build_object('status','invalid'); end if;
 operation:=(p_request->>'operationId')::uuid; template:=(p_request->>'trainingTemplateId')::uuid;
 if operation is null then return jsonb_build_object('status','invalid'); end if;
 perform pg_advisory_xact_lock(hashtextextended(owner::text||':planner:'||operation::text,0));
 select * into prior from public.planner_command_receipts where user_id=owner and operation_id=operation;
 if found then
  if prior.request is distinct from p_request then return jsonb_build_object('status','conflict'); end if;
  return jsonb_set(prior.outcome,'{status}','"already-applied"');
 end if;
 if template is not null and not exists(select 1 from public.routines where id=template and user_id=owner and deleted_at is null for share) then return jsonb_build_object('status','not-found'); end if;
 if p_request->>'operation'='create' then
  if p_request->>'activityKind' is distinct from 'training' then return jsonb_build_object('status','invalid'); end if;
 else
  if not exists(select 1 from public.planner_routine_schedules where series_id=(p_request->>'seriesId')::uuid and user_id=owner and activity_kind='training') then return jsonb_build_object('status','not-found'); end if;
 end if;
 if p_request->>'operation'='edit' then
  select jsonb_build_object('occurrenceId',p_request->>'occurrenceId','overridden',m.template_overridden,'templateId',m.template_id)
   into before_selection from fitness_private.training_occurrence_metadata m where m.occurrence_id=(p_request->>'occurrenceId')::uuid;
  before_selection:=coalesce(before_selection,jsonb_build_object('occurrenceId',p_request->>'occurrenceId','overridden',false,'templateId',null));
 end if;
 result:=planner_private.routine_before_training_template_command(p_request-'trainingTemplateId');
 if result->>'status' not in ('complete','already-applied') then return result; end if;
 if p_request->>'operation'='create' then
  source:=(result->>'seriesId')::uuid;
  update public.planner_routine_schedules set training_template_id=template where series_id=source and user_id=owner;
 else
  insert into fitness_private.training_occurrence_metadata(occurrence_id,template_overridden,template_id)
   values((p_request->>'occurrenceId')::uuid,true,template)
   on conflict on constraint training_occurrence_metadata_pkey do update set template_overridden=true,template_id=excluded.template_id;
  -- The existing edit already advances occurrence/task versions. Its returned
  -- Steps Undo must include the sidecar without invalidating its own snapshot.
  if result->>'changeId' is not null then
   update public.planner_changes set before_state=before_state||jsonb_build_object('trainingTemplateSelection',before_selection),
    after_state=after_state||jsonb_build_object('trainingTemplateSelection',jsonb_build_object('occurrenceId',p_request->>'occurrenceId','overridden',true,'templateId',template))
    where id=(result->>'changeId')::uuid and user_id=owner;
  end if;
 end if;
 update public.planner_command_receipts set request=p_request where user_id=owner and operation_id=operation;
 return result;
exception when invalid_text_representation or check_violation then return jsonb_build_object('status','invalid');
end $$;
