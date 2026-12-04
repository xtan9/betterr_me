begin;
set local lock_timeout = '5s';

-- The relational workout log already accepts normal/warmup/failure/drop.
-- A recorded snapshot calls a normal set "working". Every other kind maps directly.
alter table fitness_private.template_targets drop constraint template_targets_kind_check,
  add constraint template_targets_kind_check check (kind in ('working','warmup','failure','drop'));

-- Preserve the existing version-specific measurement, owner, and receipt checks.
-- Each replacement must match exactly once in the installed function. A drifted
-- definition aborts the transaction instead of partially upgrading the contract.
do $migration$
declare
  change record;
  definition text;
begin
  for change in select * from (values
    ('fitness_private.valid_native_completion(jsonb)',
      $old$not in ('working','warmup')$old$, $new$not in ('working','warmup','failure','drop')$new$),
    ('fitness_private.valid_recorded_completion_before_history(jsonb)',
      $old$not in ('working','warmup')$old$, $new$not in ('working','warmup','failure','drop')$new$),
    ('fitness_private.valid_recorded_completion(jsonb)',
      $old$not in('working','warmup')$old$, $new$not in('working','warmup','failure','drop')$new$),
    ('fitness_private.upload_completed_workout(uuid,jsonb)',
      $old$case item->'performed'->>'kind' when 'working' then 'normal' else 'warmup' end$old$,
      $new$case item->'performed'->>'kind' when 'working' then 'normal' else item->'performed'->>'kind' end$new$),
    ('fitness_private.verify_completed_workout()',
      $old$case item->'performed'->>'kind' when 'working' then 'normal' else 'warmup' end$old$,
      $new$case item->'performed'->>'kind' when 'working' then 'normal' else item->'performed'->>'kind' end$new$),
    ('fitness_private.correct_history_projection_before_hevy(jsonb,jsonb,jsonb)',
      $old$not in('working','warmup')$old$, $new$not in('working','warmup','failure','drop')$new$),
    ('fitness_private.correct_history_projection_before_hevy(jsonb,jsonb,jsonb)',
      $old$case changes->>field when 'working' then 'normal' else 'warmup' end$old$,
      $new$case changes->>field when 'working' then 'normal' else changes->>field end$new$),
    ('fitness_private.valid_template_target_shape(jsonb)',
      $old$in('working','warmup')$old$, $new$in('working','warmup','failure','drop')$new$),
    ('fitness_private.apply_template_change(uuid,uuid,jsonb)',
      $old$in('working','warmup')$old$, $new$in('working','warmup','failure','drop')$new$),
    ('fitness_private.start_template_workout(uuid,uuid)',
      $old$case target.kind when 'warmup' then 'warmup' else 'normal' end$old$,
      $new$case target.kind when 'working' then 'normal' else target.kind end$new$)
  ) as changes(signature, old_sql, new_sql)
  loop
    definition := pg_get_functiondef(change.signature::regprocedure);
    if cardinality(string_to_array(definition, change.old_sql)) <> 2 then
      raise exception 'Unexpected set kind contract in %', change.signature;
    end if;
    execute replace(definition, change.old_sql, change.new_sql);
  end loop;
end
$migration$;

commit;
