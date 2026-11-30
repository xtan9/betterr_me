-- Routine coverage can revisit an already covered day with no occurrence (for
-- example, the day before activation). Its timestamp update leaves the plan intact.
create or replace trigger planner_state_change
  before insert or delete on public.recurring_task_series
  for each row execute function planner_private.touch_plan_state();

create trigger planner_state_series_update
  after update on public.recurring_task_series
  for each row when (
    (to_jsonb(old) - 'updated_at') is distinct from (to_jsonb(new) - 'updated_at')
  ) execute function planner_private.touch_plan_state();

-- Rechecking a paused date upserts its intentional absence. Advance the plan
-- version for the resulting row change, including a changed absence reason.
create or replace trigger planner_state_change
  after insert or delete on public.recurring_task_intentional_absences
  for each row execute function planner_private.touch_plan_state();

create trigger planner_state_absence_update
  after update on public.recurring_task_intentional_absences
  for each row when (old is distinct from new)
  execute function planner_private.touch_plan_state();
