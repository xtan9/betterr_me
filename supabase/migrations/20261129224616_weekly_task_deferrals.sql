-- Record the committed OLD -> NEW transition, including changes made by older clients.
-- The install instant is per database, independent of build and release dates.
create table public.task_deferral_coverage (
  singleton boolean primary key default true check (singleton),
  since timestamptz not null default clock_timestamp()
);
alter table public.task_deferral_coverage enable row level security;
revoke all on public.task_deferral_coverage from public, anon, authenticated;
grant select on public.task_deferral_coverage to authenticated;
create policy read_deferral_coverage on public.task_deferral_coverage for select to authenticated using (true);

create table public.task_deferrals (
  task_version uuid primary key,
  user_id uuid not null references public.profiles(id) on delete cascade,
  task_id uuid not null references public.tasks(id) on delete cascade,
  title text not null,
  previous_day date not null,
  next_day date not null check (next_day > previous_day),
  changed_at timestamptz not null default clock_timestamp()
);
alter table public.task_deferrals enable row level security;
revoke all on public.task_deferrals from public, anon, authenticated;
grant select on public.task_deferrals to authenticated;
create policy owner_deferrals on public.task_deferrals for select to authenticated using ((select auth.uid()) = user_id);
create index task_deferrals_owner_week on public.task_deferrals(user_id, changed_at);

create function planner_private.record_task_deferral() returns trigger
language plpgsql security definer set search_path = pg_catalog as $$
begin
  insert into public.task_deferrals(task_version,user_id,task_id,title,previous_day,next_day)
    values(new.version,new.user_id,new.id,new.title,old.planned_date,new.planned_date);
  return new;
end $$;
revoke all on function planner_private.record_task_deferral() from public, anon, authenticated;
create trigger record_task_deferral after update on public.tasks for each row
  when (old.planned_date < new.planned_date and new.recurring_series_id is null)
  execute function planner_private.record_task_deferral();
insert into public.task_deferral_coverage default values;

-- Bound historical lookups to this owner and the exact task revision or time range.
create index task_capture_receipts_owner_time on public.task_capture_receipts(user_id, created_at);
create index task_capture_receipts_owner_revision on public.task_capture_receipts(user_id, (outcome->'task'->>'version'));
create index planner_changes_owner_task_revision on public.planner_changes(user_id, (after_state->'task'->>'version'));

create function public.weekly_task_deferrals(p_owner uuid, p_start timestamptz, p_end timestamptz)
returns jsonb language sql stable security invoker set search_path = pg_catalog as $$
  with scope as (
    select since from public.task_deferral_coverage
    where p_owner = auth.uid() and p_end > p_start and p_end - p_start <= interval '8 days'
  ), legacy as (
    -- Only a matching immutable version proves the state immediately BEFORE an edit.
    select r.created_at, r.outcome->'task' as task, coalesce(prior.outcome->'task', transition.task) as prior_task
    from scope join public.task_capture_receipts r on r.user_id = p_owner
      and r.created_at >= p_start and r.created_at < least(p_end,scope.since)
    left join public.task_capture_receipts prior on prior.user_id = r.user_id
      and prior.outcome->'task'->>'id' = r.request->>'taskId'
      and prior.outcome->'task'->>'version' = r.request->>'version'
    -- Completion, reopening and checklist commands also capture task revisions.
    -- Several journal entries can describe one revision; it is still one move.
    left join lateral (
      select c.after_state->'task' as task from public.planner_changes c
      where prior.operation_id is null and c.user_id=r.user_id
        and c.after_state->'task'->>'version'=r.request->>'version'
        and c.after_state->'task'->>'id'=r.request->>'taskId' limit 1
    ) transition on true
    where r.request->>'operation' = 'edit' and r.request->'changes' ? 'planned_date'
      and r.outcome->'task'->>'planned_date' is not null
      and not exists (select 1 from public.task_deferrals d where d.user_id=p_owner and d.task_version::text=r.outcome->'task'->>'version')
  ), changes as (
    select d.task_id::text as id, d.title, d.previous_day::text as previous, d.next_day::text as next, d.changed_at
    from scope join public.task_deferrals d on d.user_id=p_owner and d.changed_at >= p_start and d.changed_at < p_end
    union all
    select task->>'id', task->>'title', prior_task->>'planned_date', task->>'planned_date', created_at
    from legacy where prior_task->>'planned_date' < task->>'planned_date'
  )
  select jsonb_build_object('trackedSince', since, 'uncertain', (select count(*) from legacy where prior_task is null),
    'changes', coalesce((select jsonb_agg(jsonb_build_object('id',id,'title',title,'from',previous,'to',next,'changedAt',changed_at)
      order by changed_at,id) from changes),'[]'::jsonb)) from scope
$$;
revoke all on function public.weekly_task_deferrals(uuid,timestamptz,timestamptz) from public, anon, authenticated;
grant execute on function public.weekly_task_deferrals(uuid,timestamptz,timestamptz) to authenticated;
notify pgrst, 'reload schema';
