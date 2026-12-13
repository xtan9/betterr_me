import { historyExerciseEntries, recordedLoad, type HistoryDefinition, type HistoricalPerformance } from './history-exercise-entries';
import type { CapturedDefinition } from '@/lib/validations/workout-recording';
import type { HistoryRecord } from '@/lib/validations/train-history';
import { recordedName } from './recorded-definition';
export type ComparableSource={workoutId:string;revision:string;workoutDay:string|null;entryId:string;setId:string;weightKg:number|null;reps:number|null;durationSeconds:number|null};
export type ComparableRecord={metric:'reps'|'loadKg'|'durationSeconds';at:{kind:'loadKg'|'reps'|'assistanceKg';value:number}|null;value:number;sources:ComparableSource[]};
export type ComparableGroup={key:string;name:string;definition:CapturedDefinition;history:ComparableSource[];records:ComparableRecord[]};
export function recordedVariantKey(definition:HistoryDefinition):string{
 const identity='reference'in definition?[definition.reference.kind,definition.reference.exerciseId,...(definition.reference.kind==='custom'?[definition.reference.ownerId]:[])]:['catalog',definition.catalogKey];
 return JSON.stringify([identity,definition.equipment,definition.mode,definition.convention]);
}
export function definitionComparisonKey(definition:CapturedDefinition):string|null{
 return definition.convention === null ? null : recordedVariantKey(definition);
}
export function workingMeasures(performed:HistoricalPerformance){
 const measures:Pick<ComparableRecord,'metric'|'at'|'value'>[]=[];
 if(performed.kind!=='working'||performed.mode==='logged')return measures;
 if(performed.mode==='weight_reps'||performed.mode==='weighted_bodyweight'){
  const load=performed.mode==='weight_reps'?performed.weightKg:performed.addedWeightKg;
  measures.push({metric:'reps',at:{kind:'loadKg',value:load},value:performed.reps},
   {metric:'loadKg',at:{kind:'reps',value:performed.reps},value:load});
 }else if(performed.mode==='assisted_bodyweight')measures.push({metric:'reps',at:{kind:'assistanceKg',value:performed.assistanceKg},value:performed.reps});
 else if(performed.mode==='bodyweight_reps')measures.push({metric:'reps',at:null,value:performed.reps});
 else measures.push({metric:'durationSeconds',at:null,value:performed.durationSeconds});
 return measures;
}
/** Equal-condition records only; all tied source identities remain inspectable.
 * A legacy row without captured convention is deliberately not ranked. */
export function comparableHistory(records:HistoryRecord[]):ComparableGroup[]{
 const groups=new Map<string,ComparableGroup>();
 for(const row of records){
  for(const entry of historyExerciseEntries(row)){
   if(entry.definition.convention===null)continue;
   const key=recordedVariantKey(entry.definition);
   let group=groups.get(key);
   for(const set of entry.sets){
    const performed=set.performed;if(performed.kind!=='working'||performed.mode==='logged')continue;
    if(!group){group={key,name:recordedName(entry.definition),definition:entry.definition,history:[],records:[]};groups.set(key,group);}
    const measurements={weightKg:recordedLoad(performed),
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
