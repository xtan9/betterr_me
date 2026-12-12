-- "Today" expires at the next local midnight, including 23- and 25-hour days.
do $migration$
declare body text:=pg_get_functiondef('planner_private.assistant_finish_turn(uuid,text,jsonb)'::regprocedure);
  branch text:='case when replacement->>''temporality''=''temporary'' then now()+';
begin
  if strpos(body,branch)=0 then raise exception 'Missing temporary memory interval'; end if;
  body:=replace(body,$old$not in ('days','weeks','months')$old$,$new$not in ('days','weeks','months','today')$new$);
  body:=replace(body,$old$when 'months' then 12 when 'weeks' then 52 else 366 end$old$,$new$when 'months' then 12 when 'weeks' then 52 when 'today' then 1 else 366 end$new$);
  body:=replace(body,branch,$new$case when replacement->'validFor'->>'unit'='today' then
    (((t.created_at at time zone coalesce((select name from pg_timezone_names where name=p_output->'ui'->>'memoryTimezone'),t.reference_timezone,'UTC'))::date+1)::timestamp at time zone coalesce((select name from pg_timezone_names where name=p_output->'ui'->>'memoryTimezone'),t.reference_timezone,'UTC'))
    when replacement->>'temporality'='temporary' then now()+$new$);
  body:=replace(body,'-''allowCoachRecall'',''proposal''','-''allowCoachRecall''-''memoryTimezone'',''proposal''');
  execute body;
end $migration$;
