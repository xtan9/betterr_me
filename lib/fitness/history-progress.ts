import {recordedExerciseDefinitionSchema} from '@/lib/validations/workout-definition';
import {historyNumber} from './history-compat';
import { recordedPerformedSchema, type CapturedDefinition, type RecordedCompletion } from '@/lib/validations/workout-recording';
import type { HistoryRecord } from '@/lib/validations/train-history';
import { recordedName } from './recorded-definition';
export type ComparableSource={workoutId:string;revision:string;workoutDay:string|null;entryId:string;setId:string;weightKg:number|null;reps:number|null;durationSeconds:number|null};
export type ComparableRecord={metric:'reps'|'loadKg'|'durationSeconds';at:{kind:'loadKg'|'reps'|'assistanceKg';value:number}|null;value:number;sources:ComparableSource[]};
export type ComparableGroup={key:string;name:string;definition:CapturedDefinition;history:ComparableSource[];records:ComparableRecord[]};
export function recordedVariantKey(definition:CapturedDefinition):string{
 const identity='reference'in definition?[definition.reference.kind,definition.reference.exerciseId,...(definition.reference.kind==='custom'?[definition.reference.ownerId]:[])]:['catalog',definition.catalogKey];
 return JSON.stringify([identity,definition.equipment,definition.mode,definition.convention]);
}
export function definitionComparisonKey(definition:CapturedDefinition):string|null{
 return definition.convention === null ? null : recordedVariantKey(definition);
}
type RecordedSet = RecordedCompletion['exercises'][number]['sets'][number];
export function setPerformance(set:RecordedSet){
 return 'mode' in set.performed ? set.performed : {mode:'weight_reps' as const,...set.performed};
}
export function workingMeasures(performed:ReturnType<typeof setPerformance>){
 const measures:Pick<ComparableRecord,'metric'|'at'|'value'>[]=[];
 if(performed.kind!=='working')return measures;
 if(performed.mode==='weight_reps'||performed.mode==='weighted_bodyweight'){
  const load=performed.mode==='weight_reps'?performed.weightKg:performed.addedWeightKg;
  measures.push({metric:'reps',at:{kind:'loadKg',value:load},value:performed.reps},
   {metric:'loadKg',at:{kind:'reps',value:performed.reps},value:load});
 }else if(performed.mode==='assisted_bodyweight')measures.push({metric:'reps',at:{kind:'assistanceKg',value:performed.assistanceKg},value:performed.reps});
 else if(performed.mode==='bodyweight_reps')measures.push({metric:'reps',at:null,value:performed.reps});
 else measures.push({metric:'durationSeconds',at:null,value:performed.durationSeconds});
 return measures;
}
export function historyExerciseEntries(row:HistoryRecord):Array<RecordedCompletion['exercises'][number]>{
 if(row.state!=='alive')return [];
 if(row.current?.kind==='recorded')return row.current.document.exercises;
 if(row.current?.kind!=='legacy')return [];
 return row.current.record.exercises.flatMap(entry=>{
  const raw=entry.exercise as Record<string,unknown>|null;
  if(!raw || entry.workout_id!==row.id || raw.id!==entry.exercise_id
    || (raw.user_id!==null && raw.user_id!==row.ownerId) || typeof entry.id!=='string' || !Array.isArray(entry.sets))return [];
  // A legacy row can show what was logged even if its weight convention was
  // never captured. Its stable database identity keeps it out of ranked groups.
  const reference=raw.user_id===null ? {kind:'preset',exerciseId:raw.id} : {kind:'custom',exerciseId:raw.id,ownerId:raw.user_id};
  const definition=recordedExerciseDefinitionSchema.safeParse(raw.history_recorded_definition ?? {
   reference,name:raw.name,equipment:raw.equipment,mode:raw.exercise_type,convention:null,
  });
  if(!definition.success || definition.data.mode!==raw.exercise_type)return [];
  const saved=definition.data;
  if('reference' in saved && (saved.reference.exerciseId!==raw.id
   || (saved.reference.kind==='custom' ? saved.reference.ownerId!==raw.user_id : raw.user_id!==null)))return [];
  if('catalogKey' in saved && (raw.user_id!==null || saved.catalogKey!==raw.catalog_key))return [];
  const mode=definition.data.mode;
  const sets=entry.sets.flatMap((set:Record<string,unknown>)=>{
   if(!set||set.workout_exercise_id!==entry.id||set.is_completed!==true||typeof set.id!=='string'||!['normal','warmup','failure','drop'].includes(String(set.set_type)))return [];
   const measurement={mode,kind:set.set_type==='normal'?'working':set.set_type,
    ...(mode==='duration'?{durationSeconds:historyNumber(set.duration_seconds)}:{reps:historyNumber(set.reps)}),
    ...(mode==='weight_reps'?{weightKg:historyNumber(set.weight_kg)}:mode==='weighted_bodyweight'?{addedWeightKg:historyNumber(set.weight_kg)}:mode==='assisted_bodyweight'?{assistanceKg:historyNumber(set.weight_kg)}:{}),
   };
   const performed=recordedPerformedSchema.safeParse(measurement);
   return performed.success?[{id:set.id,performed:performed.data}]:[];
  });
  return [{id:entry.id,definition:definition.data,sets}];
 });
}
/** Equal-condition records only; all tied source identities remain inspectable.
 * A legacy row without captured convention is deliberately not ranked. */
export function comparableHistory(records:HistoryRecord[]):ComparableGroup[]{
 const groups=new Map<string,ComparableGroup>();
 for(const row of records){
  for(const entry of historyExerciseEntries(row)){
   const key=definitionComparisonKey(entry.definition);if(key===null)continue;
   let group=groups.get(key);
   for(const set of entry.sets){
    const performed=setPerformance(set);if(performed.kind!=='working')continue;
    if(!group){group={key,name:recordedName(entry.definition),definition:entry.definition,history:[],records:[]};groups.set(key,group);}
    const measurements={weightKg:'weightKg'in performed?performed.weightKg:'addedWeightKg'in performed?performed.addedWeightKg:'assistanceKg'in performed?performed.assistanceKg:null,
     reps:'reps'in performed?performed.reps:null,durationSeconds:'durationSeconds'in performed?performed.durationSeconds:null};
    const source:ComparableSource={workoutId:row.id,revision:row.revision,workoutDay:row.workoutDay,entryId:entry.id,setId:set.id,...measurements};
    group.history.push(source);
    const compare=(metric:ComparableRecord['metric'],at:ComparableRecord['at'],value:number)=>{
     const previous=group!.records.find(record=>record.metric===metric&&JSON.stringify(record.at)===JSON.stringify(at));
     if(!previous)group!.records.push({metric,at,value,sources:[source]});
     else if(value>previous.value){previous.value=value;previous.sources=[source];}
     else if(value===previous.value)previous.sources.push(source);
    };
    for(const measure of workingMeasures(performed))compare(measure.metric,measure.at,measure.value);
   }
  }
 }
 return [...groups.values()];
}
