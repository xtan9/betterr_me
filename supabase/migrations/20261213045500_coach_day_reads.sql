-- A Coach question reads existing occurrences without materializing future tasks.
create function public.coach_day_records(p_date date, p_area text, p_after uuid default null)
returns jsonb language plpgsql stable security invoker set search_path=pg_catalog,public as $$
declare
  owner_id uuid := auth.uid();
  rows jsonb;
  covered boolean;
begin
  if owner_id is null or p_date is null or p_area is null or p_area not in ('calendar','routines','training') then
    return jsonb_build_object('status','unavailable');
  end if;
  select not exists(
    select 1 from public.recurring_task_series s where s.user_id=owner_id and s.status='active'
    and s.activation_date<=p_date and coalesce(s.last_scheduled_date,p_date)>=p_date
    and (s.coverage_horizon is null or s.coverage_horizon<p_date)
  ) into covered;

  if p_area='calendar' then
    -- Include moved exceptions even when their new dates are outside the requested day.
    -- Never expand a truncated rule/exception set into apparently complete reservations.
    select coalesce(jsonb_agg(to_jsonb(event)),'[]'::jsonb) into rows from (
      select e.id,left(e.title,240) as title,e.start_date,e.end_date,e.start_time,e.end_time,e.timezone,
        e.is_recurring,e.recurrence_rule,e.end_type,e.end_date_recurrence,e.end_count,
        e.is_exception,e.recurring_event_id,e.original_date,e.session_ended_at,e.is_protected
      from public.calendar_events e where e.user_id=owner_id and (
        (e.start_date<=p_date+2 and (e.end_date>=p_date-2 or (e.is_recurring and
          (e.end_type is distinct from 'on_date' or e.end_date_recurrence is null
            or e.end_date_recurrence+(e.end_date-e.start_date)>=p_date-2))))
        or (e.is_exception and exists (
          select 1 from public.calendar_events parent where parent.id=e.recurring_event_id and parent.user_id=owner_id
          and e.original_date between p_date-(parent.end_date-parent.start_date)-2 and p_date+2
        )))
      order by e.id limit 301
    ) event;
    if jsonb_array_length(rows)>300 then return jsonb_build_object('status','too-many-events'); end if;
    return jsonb_build_object('status','complete','coverageComplete',covered,'events',rows);
  end if;

  if p_area='training' then
    select coalesce(jsonb_agg(to_jsonb(plan) order by plan.id),'[]'::jsonb) into rows from (
      select o.id,left(p.value->>'title',240) as title,p.value->>'state' as state,
        (p.value->>'completed')::boolean as completed,p.value->'templateId' as "templateId"
      from public.recurring_task_occurrences o
      join public.planner_routine_schedules r on r.series_id=o.series_id and r.user_id=owner_id and r.activity_kind='training'
      cross join lateral (select planner_private.training_plan(o.id) as value) p
      where (p_after is null or o.id>p_after) and p.value->>'plannedDay'=p_date::text
      order by o.id limit 51
    ) plan;
  else
    select coalesce(jsonb_agg(to_jsonb(item) order by item.id),'[]'::jsonb) into rows from (
      select o.id,left(coalesce(t.title,o.details->>'title'),240) as title,o.state,
        (o.state='completed' or coalesce(t.is_completed,false)) as completed,r.activity_kind as activity,
        h.timing_mode as timing,v.period,e.start_time as start,e.end_time as "end",e.timezone
      from public.recurring_task_occurrences o
      join public.planner_routine_schedules r on r.series_id=o.series_id and r.user_id=owner_id
      left join public.tasks t on t.id=o.task_id and t.user_id=owner_id
      left join public.calendar_events e on e.routine_occurrence_id=o.id and e.user_id=owner_id
      left join public.planner_routine_period_placements v on v.occurrence_id=o.id and v.user_id=owner_id
      left join lateral (
        select timing_mode from public.planner_routine_schedule_revisions
        where user_id=owner_id and series_id=o.series_id and effective_from<=o.scheduled_date
        order by effective_from desc limit 1
      ) h on true
      where (p_after is null or o.id>p_after) and case when r.activity_kind='training' then
        (planner_private.training_plan(o.id)->>'plannedDay')::date
        else coalesce(e.start_date,v.date,o.scheduled_date) end=p_date
      order by o.id limit 51
    ) item;
  end if;
  return jsonb_build_object('status','complete','coverageComplete',covered,
    'records',case when jsonb_array_length(rows)>50 then rows-50 else rows end,
    'nextCursor',case when jsonb_array_length(rows)>50 then rows->49->>'id' end);
end $$;
revoke all on function public.coach_day_records(date,text,uuid) from public,anon,service_role;
grant execute on function public.coach_day_records(date,text,uuid) to authenticated;
