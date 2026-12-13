-- Apply measurement eligibility before limiting the chronological list.
create function fitness_private.coach_target_options(p_exercise text,p_from date,p_day date,p_modes text[]) returns jsonb
language plpgsql security definer set search_path='' as $$
declare first_day date:=coalesce(p_day,p_from); last_day date:=coalesce(p_day,p_from+27); series uuid; coverage jsonb; choices jsonb;
begin
 if auth.uid() is null or p_from is null or first_day<p_from then return '[]'::jsonb; end if;
 for series in select s.id from public.recurring_task_series s
  join public.planner_routine_schedules r on r.series_id=s.id and r.user_id=s.user_id and r.activity_kind='training'
  where s.user_id=auth.uid() and s.status<>'ended' and exists(
   select from public.routine_exercises e join public.exercises x on x.id=e.exercise_id
   where e.routine_id=r.training_template_id and (p_modes is null or x.exercise_type::text=any(p_modes)) and (x.user_id is null or x.user_id=s.user_id)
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
  where s.user_id=auth.uid() and (p_modes is null or x.exercise_type::text=any(p_modes)) and length(btrim(p_exercise)) between 1 and 180
   and (x.id::text=p_exercise or x.catalog_key=p_exercise or strpos(lower(x.name),lower(btrim(p_exercise)))>0)
   and (info.option->>'day')::date between first_day and last_day
  order by info.option->>'day',occ.id,e.id limit 9
 ) matches;
 return choices;
end $$;
create function public.coach_target_options(p_exercise text,p_from date,p_day date,p_modes text[]) returns jsonb language sql security invoker set search_path='' as $$select fitness_private.coach_target_options(p_exercise,p_from,p_day,p_modes)$$;

create or replace function fitness_private.coach_target_options(p_exercise text,p_from date,p_day date) returns jsonb
language sql security definer set search_path='' as $$select fitness_private.coach_target_options(p_exercise,p_from,p_day,null)$$;
revoke all on function fitness_private.coach_target_options(text,date,date,text[]),public.coach_target_options(text,date,date,text[]) from public,anon,service_role;
grant execute on function fitness_private.coach_target_options(text,date,date,text[]),public.coach_target_options(text,date,date,text[]) to authenticated;
