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
