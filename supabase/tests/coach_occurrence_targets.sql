-- constrained-sql-fixture: true
begin;
select set_config('test.target_seq',last_value::text,true),set_config('test.target_called',is_called::text,true) from public.assistant_messages_sequence_seq;
select public.sql_fixture_create_auth_user('48520000-0000-4000-8000-000000000001','coach-target-owner@example.test');
select public.sql_fixture_create_auth_user('48520000-0000-4000-8000-000000000002','coach-target-other@example.test');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"48520000-0000-4000-8000-000000000001","role":"authenticated"}',true);
do $$
declare fixture_template uuid:=gen_random_uuid(); exercise uuid:='48520000-0000-4000-8000-000000000010'; entry uuid:=gen_random_uuid(); c uuid:=gen_random_uuid();
 turn uuid:=gen_random_uuid(); stale uuid:=gen_random_uuid(); target_day date:=current_date+2; answer jsonb; choices jsonb; a uuid;b uuid;
 bodyweight uuid:=gen_random_uuid(); many_entries jsonb; body_template uuid:=gen_random_uuid();
 target jsonb:='{"sets":3,"weightKg":20,"reps":8}'; original jsonb;
 output jsonb:='{"message":"Review","intent":"conversation","planning":null,"missing":[],"ui":{"quickReplies":[]},"capture":{"message":"Review","items":[]},"memoryUpdates":[]}';
begin
 answer:=public.execute_train_exercise_command(jsonb_build_object('protocolVersion',1,'operationId',exercise,'command',jsonb_build_object('kind','create','definition',jsonb_build_object('name','Fixture shoulder press','primaryMuscle','shoulders','secondaryMuscles','[]'::jsonb,'equipment','dumbbell','mode','weight_reps','convention','per-dumbbell'))));
 if answer->>'status' is distinct from 'accepted' then raise exception 'Exercise fixture failed %',answer; end if;
 answer:=public.execute_train_template_command(jsonb_build_object('protocolVersion',1,'operationId',fixture_template,'command',jsonb_build_object('kind','create','name','Push A','notes',null,'entries',jsonb_build_array(jsonb_build_object('id',entry,'exerciseId',exercise,'notes',null,'restSeconds',60,'targets',jsonb_build_array(jsonb_build_object('id',gen_random_uuid(),'kind','working','measurements','{"weightKg":15,"reps":6,"durationSeconds":null,"distanceMeters":null}'::jsonb)))))));
 if answer->>'status' is distinct from 'accepted' then raise exception 'Template fixture failed %',answer; end if;
 for i in 0..1 loop
  answer:=public.planner_routine_command(jsonb_build_object('operation','create','operationId',gen_random_uuid(),'activityKind','training','repeatMode','once','title','Press day','date',target_day+i,'startTime','10:00','endTime','11:00','timezone','UTC','protected',false,'rule','{"frequency":"daily","interval":1}'::jsonb,'trainingTemplateId',fixture_template));
  if answer->>'status' is distinct from 'complete' then raise exception 'Plan fixture failed %',answer; end if;
 end loop;
 choices:=public.coach_target_options(exercise::text,current_date,null);
 if jsonb_array_length(choices)<>2 or choices->0->'before'->0->>'reps'<>'6' then raise exception 'Choice mismatch %',choices; end if;
 a:=(choices->0->>'occurrenceId')::uuid; b:=(choices->1->>'occurrenceId')::uuid;
 original:=public.read_train_templates(fixture_template,null)->'template';
 output:=jsonb_set(output,'{ui,workoutTarget}',jsonb_build_object('choices',choices,'target',target));
 perform public.assistant_begin_turn(turn,c,true,repeat('a',64),'[{"role":"user","content":"Set the next workout target"}]');
 perform public.assistant_finish_turn(turn,repeat('a',64),output);
 if public.read_occurrence_targets(array[a,b])<>'[]'::jsonb then raise exception 'Preview wrote a target'; end if;
 if public.confirm_coach_workout_target(turn,a,entry)<>'saved' or public.confirm_coach_workout_target(turn,a,entry)<>'saved'
 or public.confirm_coach_workout_target(turn,b,entry)<>'changed' then raise exception 'Confirmation replay failed'; end if;
 answer:=public.read_occurrence_targets(array[a,b]);
 if jsonb_array_length(answer)<>1 or answer->0->'target' is distinct from target or (answer->0->>'occurrenceId')::uuid<>a
 or public.read_train_templates(fixture_template,null)->'template' is distinct from original then raise exception 'Target escaped its occurrence %',answer;end if;
 perform public.assistant_begin_turn(stale,c,false,repeat('b',64),'[{"role":"user","content":"Use stale review"}]');
 perform public.assistant_finish_turn(stale,repeat('b',64),output);
 if public.confirm_coach_workout_target(stale,a,entry)<>'changed' then raise exception 'Stale target overwrote edit'; end if;
 answer:=public.planner_routine_command(jsonb_build_object('operation','create','operationId',gen_random_uuid(),'activityKind','training','repeatMode','recurring','title','Recurring press','date',target_day,'startTime','12:00','endTime','13:00','timezone','UTC','protected',false,'rule','{"frequency":"daily","interval":1}'::jsonb,'trainingTemplateId',fixture_template));
 if answer->>'status' is distinct from 'complete' then raise exception 'Recurring fixture failed %',answer;end if;
 choices:=public.coach_target_options(exercise::text,current_date,target_day+40);
 if jsonb_array_length(choices)<>1 or choices->0->>'day'<>(target_day+40)::text then raise exception 'Missing future occurrence %',choices;end if;
 -- Nine earlier same-name bodyweight entries must not hide the loaded prescription.
 answer:=public.execute_train_exercise_command(jsonb_build_object('protocolVersion',1,'operationId',bodyweight,'command',jsonb_build_object('kind','create','definition',jsonb_build_object('name','Fixture shoulder press bodyweight','primaryMuscle','shoulders','secondaryMuscles','[]'::jsonb,'equipment','bodyweight','mode','bodyweight_reps','convention','bodyweight-repetitions'))));
 if answer->>'status' is distinct from 'accepted' then raise exception 'Bodyweight exercise %',answer;end if;
 select jsonb_agg(jsonb_build_object('id',gen_random_uuid(),'exerciseId',bodyweight,'notes',null,'restSeconds',60,'targets',jsonb_build_array(jsonb_build_object('id',gen_random_uuid(),'kind','working','measurements','{"weightKg":null,"reps":5,"durationSeconds":null,"distanceMeters":null}'::jsonb)))) into many_entries from generate_series(1,9);
 answer:=public.execute_train_template_command(jsonb_build_object('protocolVersion',1,'operationId',body_template,'command',jsonb_build_object('kind','create','name','Bodyweight','notes',null,'entries',many_entries)));
 if answer->>'status' is distinct from 'accepted' then raise exception 'Bodyweight template %',answer;end if;
 answer:=public.planner_routine_command(jsonb_build_object('operation','create','operationId',gen_random_uuid(),'activityKind','training','repeatMode','once','title','Bodyweight day','date',current_date,'startTime','10:00','endTime','11:00','timezone','UTC','protected',false,'rule','{"frequency":"daily","interval":1}'::jsonb,'trainingTemplateId',body_template));
 if answer->>'status' is distinct from 'complete' then raise exception 'Bodyweight plan %',answer;end if;
 choices:=public.coach_target_options('Fixture shoulder press',current_date,null,array['weight_reps','weighted_bodyweight','assisted_bodyweight']);
 if jsonb_array_length(choices)=0 or exists(select from jsonb_array_elements(choices) r where r->>'exerciseId'<>exercise::text) then raise exception 'Earlier incompatible modes hid the intended workout %',choices;end if;
 perform set_config('request.jwt.claims','{"sub":"48520000-0000-4000-8000-000000000002","role":"authenticated"}',true);
 if public.read_occurrence_targets(array[a,b])<>'[]'::jsonb or public.coach_target_options(exercise::text,current_date,null)<>'[]'::jsonb
 or public.confirm_coach_workout_target(turn,a,entry)<>'changed' then raise exception 'Foreign target visible'; end if;
end $$;
reset role;
select setval('public.assistant_messages_sequence_seq',current_setting('test.target_seq')::bigint,current_setting('test.target_called')::boolean);
rollback;
