-- constrained-sql-fixture: true
begin;
select public.sql_fixture_create_auth_user('68a00000-0000-0000-0000-000000000001','weekly-owner@example.test');
select public.sql_fixture_create_auth_user('68a00000-0000-0000-0000-000000000002','weekly-other@example.test');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"68a00000-0000-0000-0000-000000000001","role":"authenticated"}',true);
do $$
declare
  owner_id uuid := auth.uid();
  task jsonb; previous jsonb; report jsonb; op uuid := gen_random_uuid();
  start_at timestamptz := clock_timestamp(); end_at timestamptz;
begin
  task := public.task_capture_command('create',gen_random_uuid(),null,null,
    '{"title":"Prepare interview","planned_date":"2026-11-23"}')->'task';
  previous := task;
  task := public.task_capture_command('edit',op,(task->>'id')::uuid,(task->>'version')::uuid,'{"planned_date":"2026-11-25"}')->'task';
  perform public.task_capture_command('edit',op,(previous->>'id')::uuid,(previous->>'version')::uuid,'{"planned_date":"2026-11-25"}');
  task := public.task_capture_command('edit',gen_random_uuid(),(task->>'id')::uuid,(task->>'version')::uuid,'{"planned_date":"2026-11-24"}')->'task';
  task := public.task_capture_command('edit',gen_random_uuid(),(task->>'id')::uuid,(task->>'version')::uuid,'{"planned_date":"2026-11-26"}')->'task';
  task := public.task_capture_command('edit',gen_random_uuid(),(task->>'id')::uuid,(task->>'version')::uuid,'{"planned_date":null}')->'task';
  perform public.task_capture_command('edit',gen_random_uuid(),(task->>'id')::uuid,(task->>'version')::uuid,'{"planned_date":"2026-11-30"}');
  end_at := clock_timestamp();
  report := public.weekly_task_deferrals(owner_id,start_at,end_at);
  if report->>'trackedSince' is null or jsonb_array_length(report->'changes') is distinct from 2
    or report#>>'{changes,0,from}' is distinct from '2026-11-23' or report#>>'{changes,1,to}' is distinct from '2026-11-26'
    or (report->>'uncertain')::integer is distinct from 0 then raise exception 'Wrong move history: %',report; end if;
  if public.weekly_task_deferrals(owner_id,end_at,end_at + interval '7 days')->'changes' is distinct from '[]'::jsonb
    then raise exception 'Unrelated week contained a move'; end if;
  perform set_config('request.jwt.claims','{"sub":"68a00000-0000-0000-0000-000000000002","role":"authenticated"}',true);
  if public.weekly_task_deferrals(owner_id,start_at,end_at) is not null
    or exists (select 1 from public.task_deferrals where user_id=owner_id) then raise exception 'Foreign history visible'; end if;
end $$;
rollback;
