import { z } from 'zod';
import type { SupabaseClient } from '@supabase/supabase-js';
import { historyDay, historyId } from '@/lib/validations/train-history';
import { planVersion } from '@/lib/validations/train-plans';
import { getLocalDateInTimeZone } from '@/lib/recurring-tasks/scheduling';
import type { ToolSet } from 'ai';
import type { ExerciseHistoryPage } from './coach-exercise-history';

const count = z.number().int().min(1).max(30);
const reps = z.number().int().min(1).max(10000);
const load = z.number().finite().nonnegative().max(10000);
const seconds = z.number().int().min(1).max(86400);
export const targetValues = z.object({sets:count,weightKg:load.optional(),reps:reps.optional(),durationSeconds:seconds.optional()}).strict();
const option = z.object({
  occurrenceId:historyId, entryId:historyId, exerciseId:historyId, templateId:historyId, templateVersion:z.string(),
  position:z.number().int().nonnegative(), planVersion, overrideVersion:historyId.nullable(), day:historyDay, title:z.string().max(200), name:z.string().max(200),
  mode:z.enum(['weight_reps','weighted_bodyweight','assisted_bodyweight','bodyweight_reps','duration']), convention:z.string(),
  before:z.array(z.object({weightKg:z.string().nullable(),reps:z.string().nullable(),durationSeconds:z.string().nullable()})).max(30),
}).strict();
type Review = {target:z.infer<typeof targetValues>;choices:z.infer<typeof option>[]};

type Source = {exerciseRef:string;workoutId:string;revision:string;day:string|null;name:string;sets:{entryId:string;setId:string}[]};
type Guard = <T>(operation:()=>Promise<T>)=>Promise<T|{status:'unavailable'|'limit-reached'}>;

export function coachWorkoutTargets(client:SupabaseClient, read:Guard, timezone:string, referenceAt:number|undefined, allowReview:boolean, locale:'en'|'zh',priorSources?:unknown) {
  let review:Review|undefined;
  const sources=new Map<string,Source>();
  let generation=0;
  return {
    collect(result:ExerciseHistoryPage) {
      const label=result.exercise.name, name=typeof label==='string'?label:label[locale];
      for(const row of result.sessions) {
        const key=row.workoutId+'|'+result.exercise.variantKey;
        if (!sources.has(key) && sources.size>=12) continue;
        const sets=new Map([...row.sets,...(sources.get(key)?.sets??[])].map(set=>[set.setId,{entryId:set.entryId,setId:set.setId}]));
        sources.set(key,{exerciseRef:result.exercise.exerciseRef,workoutId:row.workoutId,revision:row.revision,day:row.day,name,sets:[...sets.values()].slice(0,40)});
      }
    },
    sources:()=>[...sources.values()],
    review:()=>review,
    reset:()=>{generation++;review=undefined;sources.clear();},
    tools:(allowReview?{prepareWorkoutTarget:{
      description:'When the user asks to save working-set targets for an upcoming planned workout, prepare a phone review. Pass null when the user means the single exercise just compared. Otherwise use the exercise name, catalog key (strength.*), or exercise ID. When searching a preset by name, prefer its catalog English name. Use the user’s explicit set count and all measurements for that mode (load in kilograms, reps, or duration in seconds). Ask for missing values. Without a day, show the next available choices in the next 28 days. An explicit upcoming day can be further away. The phone lets the user choose a dated occurrence and explicitly confirm. Reply as conversation, no capture actions. Never claim it is saved.',
      inputSchema:targetValues.extend({exercise:z.string().trim().min(1).max(180).nullable(),day:historyDay.optional()}),
      execute:({exercise,day,...target}:z.infer<typeof targetValues>&{exercise:string|null;day?:string})=>{
        const attempt=++generation;
        review=undefined;
        return read(async()=>{
          const previous=z.array(z.object({exerciseRef:z.string().min(1).max(180)})).max(12).safeParse(priorSources);
          const refs=new Set((sources.size?[...sources.values()]:previous.success?previous.data:[]).map(s=>s.exerciseRef));
          const query=exercise??(refs.size===1?[...refs][0]:undefined);
          if(!query)return {status:'clarify-exercise'};
          const modes=target.durationSeconds!==undefined && target.weightKg===undefined && target.reps===undefined ? ['duration']
            : target.reps!==undefined && target.durationSeconds===undefined ? (target.weightKg===undefined?['bodyweight_reps']:['weight_reps','weighted_bodyweight','assisted_bodyweight']) : null;
          const lookup=async (p_modes:string[]|null)=>{
            const {data,error}=await client.rpc('coach_target_options',{p_exercise:query,p_from:getLocalDateInTimeZone(new Date(referenceAt??Date.now()),timezone),p_day:day??null,p_modes});
            if(error)throw error;
            return option.array().max(9).parse(data);
          };
          let options=await lookup(modes);
          if(!options.length && modes)options=await lookup(null);
          if(!options.length)return {status:'no-matching-plan',window:day??'next-28-days'};
          const eligible=options.filter(row=>row.mode==='duration' ? target.durationSeconds!==undefined && target.reps===undefined && target.weightKg===undefined
            : target.reps!==undefined && target.durationSeconds===undefined && (row.mode==='bodyweight_reps'?target.weightKg===undefined:target.weightKg!==undefined));
          const choices=eligible.slice(0,8);
          if(!choices.length)return {status:'clarify-measurements',modes:[...new Set(options.map(row=>row.mode))]};
          if(attempt!==generation)return {status:'superseded'};
          review={choices,target};
          return {status:'ready-for-review',more:options.length===9,choices:choices.map(({name,title,day,mode,convention})=>({name,title,day,mode,convention})),target};
        });
      },
    }}:{}) as ToolSet,
  };
}
