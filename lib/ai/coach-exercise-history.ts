import type { SupabaseClient } from '@supabase/supabase-js';
import { z } from 'zod';
import { createHash } from 'node:crypto';
import { historyExerciseEntries, recordedLoad, type HistoricalPerformance } from '@/lib/fitness/history-exercise-entries';
import { recordedVariantKey, workingMeasures } from '@/lib/fitness/history-progress';
import { readCurrentProgress } from '@/lib/fitness/train-history';
import { historyId, type HistoryRecord } from '@/lib/validations/train-history';
import type { CapturedDefinition } from '@/lib/validations/workout-recording';

export const exerciseHistoryInput = z.object({
  name: z.string().trim().min(1).max(150).nullable().describe('English, Chinese or custom recorded name. Use null to compare the exercise selected in this chat.'),
  variantKey: z.string().max(512).optional().describe('Only a choice returned by this tool, after resolving ambiguity.'),
  limit: z.number().int().min(1).max(5).optional().describe('Recent workouts, or earlier workouts in addition to the selected session. Default 3.'),
  beforeWorkoutId: historyId.optional().describe('For older sessions pass nextBeforeWorkoutId from the preceding page. Keep the same exercise and load.'),
  loadKg: z.number().finite().nonnegative().optional().describe('Optional exact recorded load in kg for working sets only. Assistance and added load keep their recorded meaning.'),
}).strict();

type Input = z.infer<typeof exerciseHistoryInput>;
type Selection = {id:string; entries:string[]};
type IndexedWorkout = {record:HistoryRecord; entries:ReturnType<typeof historyExerciseEntries>};
type Performed = HistoricalPerformance;
type Measure = ReturnType<typeof workingMeasures>[number];

const normalize = (text:string) => text.normalize('NFKC').toLowerCase().trim().replace(/\s+/g,' ');

function candidates(workouts:IndexedWorkout[], name:string|null, selected?:Selection) {
  const found = new Map<string,{exerciseRef:string;name:CapturedDefinition['name'];equipment:string;mode:string;convention:string|null;latestDay:string|null;score:number}>();
  const query = name === null ? null : normalize(name);
  let highestScore = 0;
  for (const {record,entries} of workouts) {
    for (const entry of entries) {
      if (query===null && !selected?.entries.includes(entry.id)) continue;
      const definition = entry.definition;
      const names = (typeof definition.name==='string' ? [definition.name] : Object.values(definition.name)).map(normalize);
      const score = query===null || names.includes(query) ? 2 : names.some(label=>label.includes(query)) ? 1 : 0;
      const key = recordedVariantKey(definition);
      const previous = found.get(key);
      if (previous) previous.score = Math.max(previous.score,score);
      else found.set(key,{exerciseRef:'catalogKey' in definition?definition.catalogKey:definition.reference.exerciseId,name:definition.name,equipment:definition.equipment,mode:definition.mode,
        convention:definition.convention,latestDay:record.workoutDay,score});
      highestScore = Math.max(highestScore,score);
    }
  }
  if (!highestScore) return [];
  return [...found.entries()].filter(([,variant])=>variant.score===highestScore).map(([key,variant])=>{
    const name = typeof variant.name==='string' ? variant.name.slice(0,150) : {en:variant.name.en.slice(0,150),zh:variant.name.zh.slice(0,150)};
    const variantKey = createHash('sha256').update(key).digest('hex');
    return {key,choice:{variantKey,exerciseRef:variant.exerciseRef,name,equipment:variant.equipment,mode:variant.mode,convention:variant.convention,latestDay:variant.latestDay}};
  });
}

function workoutObservation({record,entries}:IndexedWorkout, key:string, loadKg?:number, selectedEntries?:string[]) {
  const sets:Array<Performed & {entryId:string;setId:string}> = [];
  const best = new Map<string,Measure & {entryId:string;setId:string}>();
  let setCount = 0;
  let workingSetCount = 0;
  for (const entry of entries) {
    if ((selectedEntries && !selectedEntries.includes(entry.id)) || recordedVariantKey(entry.definition)!==key) continue;
    for (const set of entry.sets) {
      const performed = set.performed;
      if (loadKg !== undefined && (performed.kind!=='working' || recordedLoad(performed)!==loadKg)) continue;
      setCount++;
      if (performed.kind === 'working') workingSetCount++;
      if (sets.length < 20) sets.push({entryId:entry.id,setId:set.id,...performed});
      if (entry.definition.convention===null) continue;
      for (const measure of workingMeasures(performed)) {
        const id = JSON.stringify([measure.metric,measure.at]);
        if (!best.has(id) || best.get(id)!.value < measure.value) best.set(id,{...measure,entryId:entry.id,setId:set.id});
      }
    }
  }
  return {session:{workoutId:record.id,revision:record.revision,day:record.workoutDay,setCount,workingSetCount,
    moreSets:setCount>sets.length,sets},best};
}

function compare(observations:ReturnType<typeof workoutObservation>[]) {
  const shared:Array<Omit<Measure,'value'> & {values:(number|null)[]}> = [];
  for (const [key,measure] of observations[0]?.best ?? []) {
    const values = observations.map(row=>row.best.get(key)?.value ?? null);
    if (values.slice(1).some(value=>value!==null)) shared.push({metric:measure.metric,at:measure.at,values});
  }
  return {comparisons:shared.slice(0,20),moreComparisons:shared.length>20};
}

export type ExerciseHistoryPage = {exercise:{name:CapturedDefinition['name'];variantKey:string;exerciseRef:string};sessions: {workoutId:string;revision:string;day:string|null;sets:{entryId:string;setId:string}[]}[]};
function summarize(records:HistoryRecord[], input:Input, selected?:Selection, collect?:(page:ExerciseHistoryPage)=>void) {
  // The authority orders by civil day, full-precision instant and ID. Slicing at
  // the selected identity preserves that order for multiple workouts on one day.
  const anchorIndex = input.name === null ? records.findIndex(record=>record.id===selected?.id && record.state==='alive') : 0;
  if (anchorIndex < 0) return {status:'selection-unavailable'};
  const workouts = records.slice(anchorIndex).filter(row=>row.state==='alive').map(record=>({record,entries:historyExerciseEntries(record)}));
  const incomplete = workouts.some(({record,entries})=>{
    if (record.current?.kind!=='legacy') return record.current?.kind==='unsupported';
    const raw = record.current.record.exercises;
    return entries.length!==raw.length || entries.some((entry,index)=>{
      const sets = raw[index].sets;
      return !Array.isArray(sets) || sets.filter(set=>set?.is_completed===true).length!==entry.sets.length;
    });
  });
  const options = candidates(input.name===null ? workouts.slice(0,1) : workouts,input.name,selected);
  if (!options.length) return {status:input.name===null?'selection-unavailable':'not-found',incomplete};
  const choice = input.variantKey ? options.find(option=>option.choice.variantKey===input.variantKey) : options.length===1 ? options[0] : undefined;
  if (!choice) return {status:'choose-exercise',incomplete,choices:options.slice(0,10).map(option=>option.choice),moreChoices:options.length>10};
  const observations:ReturnType<typeof workoutObservation>[] = [];
  const limit = (input.limit ?? 3) + (input.name===null ? 1 : 0);
  let pageWorkouts = workouts;
  if (input.beforeWorkoutId) {
    const cursor = workouts.findIndex(({record})=>record.id===input.beforeWorkoutId);
    if (cursor<0) return {status:'cursor-unavailable'};
    const earlier = workouts.slice(cursor+1);
    pageWorkouts = input.name===null ? [workouts[0],...earlier] : earlier;
  }
  for (const [index,workout] of pageWorkouts.entries()) {
    const anchor = input.name===null && index===0;
    const observation = workoutObservation(workout,choice.key,input.loadKg,anchor ? selected?.entries : undefined);
    if (anchor || observation.session.setCount>0) observations.push(observation);
    if (observations.length>limit) break;
  }
  const page = observations.slice(0,limit);
  const sessions=page.map(row=>row.session);
  const comparison = compare(page);
  collect?.({exercise:choice.choice,sessions:page.map(({session,best})=>{
    const winners = comparison.comparisons.flatMap(({metric,at})=>{
      const set=best.get(JSON.stringify([metric,at]));
      return set?[{entryId:set.entryId,setId:set.setId}]:[];
    });
    const sets=new Map((comparison.comparisons.length?winners:session.sets).map(set=>[set.setId,{entryId:set.entryId,setId:set.setId}]));
    return {...session,sets:[...sets.values()]};
  })});
  return {status:'complete',exercise:choice.choice,selectedWorkoutId:input.name===null ? selected?.id : undefined,
    incomplete,nextBeforeWorkoutId:observations.length>limit ? page[page.length-1].session.workoutId : null,
    sessions,...comparison};
}

export function exerciseHistoryReader(client:SupabaseClient, owner:string, selected?:Selection, collect?:(page:ExerciseHistoryPage)=>void) {
  // A clarification or a second load query in the same turn uses the same revisions.
  let snapshot:ReturnType<typeof readCurrentProgress> | undefined;
  return async (input:Input) => {
    if (input.name===null && !selected) return {status:'selection-unavailable'};
    snapshot ??= readCurrentProgress(client,owner);
    const history = await snapshot;
    return history ? summarize(history.records,input,selected,collect) : {status:'unavailable'};
  };
}
