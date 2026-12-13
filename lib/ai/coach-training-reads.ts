import type { SupabaseClient } from '@supabase/supabase-js';
import { z } from 'zod';
import { readCurrentHistory, readCurrentRecord } from '@/lib/fitness/train-history';
import { historyNumber } from '@/lib/fitness/history-compat';
import { readTemplates } from '@/lib/fitness/template-read';
import { historyCursor, historyDay, historyId, type HistoryRecord } from '@/lib/validations/train-history';
import { recordedTime } from '@/lib/validations/workout-recording';
import type { TemplateRead } from '@/lib/validations/train-templates';
import { exerciseHistoryInput, exerciseHistoryReader, type ExerciseHistoryPage } from './coach-exercise-history';
import { WorkoutsDB } from '@/lib/db/workouts';
import type { ToolSet } from 'ai';

type GuardedRead = <T>(load: () => Promise<T>) => Promise<T | {status: 'limit-reached' | 'unavailable'}>;
const scalar = z.union([z.number(), z.string().max(100), z.null()]).optional();
const legacyEntry = z.object({
  id: historyId, workout_id: historyId, exercise_id: historyId,
  exercise: z.object({id:historyId,user_id:historyId.nullable(),name:z.string(),exercise_type:z.string().optional()}),
  sets: z.array(z.object({workout_exercise_id:historyId,is_completed:z.boolean(),reps:scalar,weight_kg:scalar,duration_seconds:scalar,distance_meters:scalar,rpe:scalar,set_type:z.string().nullable().optional()})),
});

function legacyMeasurements({weight_kg,reps,duration_seconds,distance_meters,rpe,set_type}:z.infer<typeof legacyEntry>['sets'][number]) {
  return {weight_kg,reps,duration_seconds,distance_meters,rpe,set_type};
}

function workoutSummary(record: HistoryRecord) {
  const current=record.current;
  if (current?.kind==='recorded') {
    const doc=current.document;
    return {id:record.id,day:record.workoutDay,format:current.kind,exerciseCount:doc.exercises.length,
      title:'templateOrigin' in doc ? doc.templateOrigin?.content.name : undefined,durationSeconds:recordedTime(doc).durationSeconds};
  }
  const workout=current?.kind==='legacy' ? current.record.workout : null;
  return {id:record.id,day:record.workoutDay,format:current?.kind,title:typeof workout?.title==='string'?workout.title.slice(0,150):undefined,
    durationSeconds:historyNumber(workout?.duration_seconds)};
}

function workoutDetails(record: HistoryRecord, offset: number, selected?:string[]) {
  const current=record.current;
  if (current?.kind!=='recorded' && current?.kind!=='legacy') return {status:'unsupported'};
  const recorded=current.kind==='recorded' ? current.document.exercises.filter(entry=>!selected||selected.includes(entry.id)) : [];
  const legacy=current.kind==='legacy' ? current.record.exercises.filter(entry=>!selected||selected.includes(String(entry.id))) : [];
  const count=recorded.length+legacy.length;
  if(selected && !count)return {status:'not-found'};
  const exercises=current.kind==='recorded' ? recorded.slice(offset,offset+10).map(({definition,sets})=>({
    name:definition.name, mode:definition.mode, convention:definition.convention,
    sets:sets.slice(0,20).map(set=>set.performed),setCount:sets.length,
  })) : legacy.slice(offset,offset+10).map(raw=>{
    const entry=legacyEntry.parse(raw);
    if (entry.workout_id!==record.id || entry.exercise.id!==entry.exercise_id
      || entry.exercise.user_id!==null && entry.exercise.user_id!==record.ownerId
      || entry.sets.some(set=>set.workout_exercise_id!==entry.id)) throw new Error('Invalid workout entry');
    const sets=entry.sets.filter(set=>set.is_completed);
    return {name:entry.exercise.name.slice(0,150),mode:entry.exercise.exercise_type,convention:null,setCount:sets.length,
      sets:sets.slice(0,20).map(legacyMeasurements)};
  });
  return {status:'complete',...workoutSummary(record),exercises,moreExercises:offset+10<count};
}

export function coachTrainingReads(client: SupabaseClient, owner: string, read: GuardedRead, selectedExercise?:{id:string;entries:string[]}, collect?:(page:ExerciseHistoryPage)=>void) {
  const exerciseHistory = exerciseHistoryReader(client,owner,selectedExercise,collect);
  return {
    readExerciseHistory: {
      description:'Find a recorded exercise by name or use the selected exercise (name null). Compare the latest sessions, newest first. With a selection the first session is the anchor, followed only by earlier sessions. For choose-exercise ask which variant before retrying. Report dates, individual sets and the recorded convention. A null convention supports reporting individual measurements only. A null day is unknown. Comparisons are best working sets at the same condition; values align with sessions and null means no comparable set. If incomplete, older records may lack a usable definition. Do not infer progress from different loads or missing sets.',
      inputSchema:exerciseHistoryInput,
      execute:input=>read(()=>exerciseHistory(input)),
    },
    readWorkoutHistory: {
      description:'List a page of recent recorded workouts, newest first. Use the returned cursor for older workouts and readWorkout for performed sets. Synced BetterRMe and imported records only.',
      inputSchema:z.object({before:z.union([historyCursor,z.number().int().min(0).max(100000)]).nullable()}).strict(),
      execute:({before})=>read(async()=>{
        if (typeof before !== 'number') {
          const page=await readCurrentHistory(client,owner,before);
          if (page) return {status:'complete',records:page.records.map(workoutSummary),nextCursor:page.nextCursor};
          if (before) return {status:'unavailable'};
        }
        const offset=typeof before==='number'?before:0;
        const rows=await new WorkoutsDB(client).getWorkoutsWithSummary(owner,{limit:21,offset});
        return {status:'complete',records:rows.slice(0,20).map(row=>({
          id:row.id,title:row.title,startedAt:row.started_at,day:row.workoutDay,durationSeconds:row.duration_seconds,
          format:row.recordedStatus,exerciseCount:row.exerciseCount,setCount:row.totalSets,
        })),nextCursor:rows.length>20?offset+20:null};
      }),
    },
    readWorkout: {
      description:'Read actual exercises and performed sets in one saved workout. Includes up to 10 exercises starting at offset and the first 20 sets per exercise. Keep warm-up, working, drop and failure sets distinct.',
      inputSchema:z.object({id:historyId,offset:z.number().int().min(0).max(10000).optional()}).strict(),
      execute:({id,offset})=>read(async()=>{
        const record=await readCurrentRecord(client,owner,id);
        if (record===null || record?.state==='deleted') return {status:'not-found'};
        const selected=selectedExercise && selectedExercise.id===id?selectedExercise.entries:undefined;
        if (record) return workoutDetails(record,offset??0,selected);
        const saved=await new WorkoutsDB(client).getWorkoutWithExercises(id,owner);
        if (!saved || saved.status!=='completed') return {status:'not-found'};
        if (saved.recordedStatus==='unsupported') return {status:'unsupported'};
        const entries=saved.exercises.filter(entry=>!selected||selected.includes(entry.id));
        if(selected && !entries.length)return {status:'not-found'};
        const start=offset??0;
        return {status:'complete',id,title:saved.title,startedAt:saved.started_at,durationSeconds:saved.duration_seconds,
          moreExercises:start+10<entries.length,exercises:entries.slice(start,start+10).map(entry=>{
            const sets=entry.sets.filter(set=>set.is_completed);
            return {name:entry.exercise.name,mode:entry.exercise.exercise_type,setCount:sets.length,
              sets:sets.slice(0,20).map(legacyMeasurements)};
          })};
      }),
    },
    readTrainingPlans: {
      description:'Read scheduled training occurrences on a civil date, including date-only plans and completion state. A plan is not a performed workout.',
      inputSchema:z.object({day:historyDay,after:historyId.nullable()}).strict(),
      execute:({day,after})=>read(async()=>{
        const {data,error}=await client.rpc('coach_day_records',{p_date:day,p_area:'training',p_after:after});
        if (error || data?.status!=='complete' || !Array.isArray(data.records)) throw new Error('Unavailable training plans');
        return data;
      }),
    },
    readWorkoutTemplate: {
      description:'Read exercises, set targets and rest times for a named workout template from the available training templates. Targets are planned measurements.',
      inputSchema:z.object({id:historyId,offset:z.number().int().min(0).max(10000).optional()}).strict(),
      execute:({id,offset=0})=>read(async()=>{
        const response=await readTemplates(client,owner,id,null);
        if (!response.ok) return {status:response.status===404?'not-found':'unavailable'};
        const {template,definitions,startability}:TemplateRead=await response.json();
        const names=new Map(definitions.map(d=>[d.kind==='custom'?d.definition.id:d.exerciseId,
          d.kind==='unavailable'?null:d.kind==='unkeyed-preset'?d.name:d.definition.name]));
        return {status:'complete',id,name:template.name,ready:startability.ready,archived:template.archivedAt!==null,
          moreExercises:offset+10<template.entries.length,exercises:template.entries.slice(offset,offset+10).map(entry=>({
            name:names.get(entry.exerciseId),restSeconds:entry.restSeconds,
            targets:entry.targets.kind==='sets'?entry.targets.items.slice(0,20).map(({kind,measurements})=>({kind,...measurements})):null,
            targetCount:entry.targets.kind==='sets'?entry.targets.items.length:null,
          }))};
      }),
    },
  } satisfies ToolSet;
}
