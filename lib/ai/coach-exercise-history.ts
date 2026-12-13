import type { SupabaseClient } from '@supabase/supabase-js';
import { z } from 'zod';
import { historyExerciseEntries, recordedVariantKey, setPerformance, workingMeasures } from '@/lib/fitness/history-progress';
import { readCurrentProgress } from '@/lib/fitness/train-history';
import type { HistoryRecord } from '@/lib/validations/train-history';
import type { CapturedDefinition } from '@/lib/validations/workout-recording';

export const exerciseHistoryInput = z.object({
  name: z.string().trim().min(1).max(150).nullable().describe('English, Chinese or custom recorded name. Use null to compare the exercise selected in this chat.'),
  variantKey: z.string().max(512).optional().describe('Only a choice returned by this tool, after resolving ambiguity.'),
  limit: z.number().int().min(1).max(5).optional().describe('Recent workouts, or earlier workouts in addition to the selected session. Default 3.'),
  loadKg: z.number().finite().nonnegative().optional().describe('Optional exact recorded load in kg for working sets only. Assistance and added load keep their recorded meaning.'),
}).strict();

type Input = z.infer<typeof exerciseHistoryInput>;
type Selection = {id:string; entries:string[]};
type IndexedWorkout = {record:HistoryRecord; entries:ReturnType<typeof historyExerciseEntries>};
type Performed = ReturnType<typeof setPerformance>;
type Measure = ReturnType<typeof workingMeasures>[number];

function recordedLoad(set:Performed) {
  if ('weightKg' in set) return set.weightKg;
  if ('addedWeightKg' in set) return set.addedWeightKg;
  if ('assistanceKg' in set) return set.assistanceKg;
  return null;
}

const normalize = (text:string) => text.normalize('NFKC').toLowerCase().trim().replace(/\s+/g,' ');

function candidates(workouts:IndexedWorkout[], name:string|null, selected?:Selection) {
  const found = new Map<string,{variantKey:string;name:CapturedDefinition['name'];equipment:string;mode:string;convention:string|null;latestDay:string|null;exact:boolean}>();
  const query = name === null ? null : normalize(name);
  for (const {record,entries} of workouts) {
    for (const entry of entries) {
      if (query === null && !selected?.entries.includes(entry.id)) continue;
      const definition = entry.definition;
      const names = (typeof definition.name === 'string' ? [definition.name] : Object.values(definition.name)).map(normalize);
      if (query !== null && !names.some(label => label.includes(query))) continue;
      const key = recordedVariantKey(definition);
      const exact = query === null || names.includes(query);
      const match = found.get(key);
      if (match) { match.exact ||= exact; continue; }
      found.set(key,{variantKey:key,name:definition.name,equipment:definition.equipment,mode:definition.mode,
        convention:definition.convention,latestDay:record.workoutDay,exact});
    }
  }
  const options = [...found.values()];
  return options.some(option=>option.exact) ? options.filter(option=>option.exact) : options;
}

function workoutObservation({record,entries}:IndexedWorkout, key:string, loadKg?:number, selectedEntries?:string[]) {
  const sets:Array<Performed & {entryId:string;setId:string}> = [];
  const best = new Map<string,Measure>();
  let setCount = 0;
  let workingSetCount = 0;
  for (const entry of entries) {
    if ((selectedEntries && !selectedEntries.includes(entry.id)) || recordedVariantKey(entry.definition)!==key) continue;
    for (const set of entry.sets) {
      const performed = setPerformance(set);
      if (loadKg !== undefined && (performed.kind!=='working' || recordedLoad(performed)!==loadKg)) continue;
      setCount++;
      if (performed.kind === 'working') workingSetCount++;
      if (sets.length < 20) sets.push({entryId:entry.id,setId:set.id,...performed});
      if (entry.definition.convention===null) continue;
      for (const measure of workingMeasures(performed)) {
        const id = JSON.stringify([measure.metric,measure.at]);
        if (!best.has(id) || best.get(id)!.value < measure.value) best.set(id,measure);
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

function summarize(records:HistoryRecord[], input:Input, selected?:Selection) {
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
  const choice = input.variantKey ? options.find(option=>option.variantKey===input.variantKey) : options.length===1 ? options[0] : undefined;
  if (!choice) return {status:'choose-exercise',choices:options.slice(0,10),moreChoices:options.length>10};
  const observations:ReturnType<typeof workoutObservation>[] = [];
  const limit = (input.limit ?? 3) + (input.name===null ? 1 : 0);
  for (const [index,workout] of workouts.entries()) {
    const anchor = input.name===null && index===0;
    const observation = workoutObservation(workout,choice.variantKey,input.loadKg,anchor ? selected?.entries : undefined);
    if (anchor || observation.session.setCount>0) observations.push(observation);
    if (observations.length>limit) break;
  }
  const page = observations.slice(0,limit);
  return {status:'complete',exercise:choice,selectedWorkoutId:input.name===null ? selected?.id : undefined,
    incomplete,moreSessions:observations.length>limit,sessions:page.map(row=>row.session),...compare(page)};
}

export function exerciseHistoryReader(client:SupabaseClient, owner:string, selected?:Selection) {
  // A clarification or a second load query in the same turn uses the same revisions.
  let snapshot:ReturnType<typeof readCurrentProgress> | undefined;
  return async (input:Input) => {
    if (input.name===null && !selected) return {status:'selection-unavailable'};
    snapshot ??= readCurrentProgress(client,owner);
    const history = await snapshot;
    return history ? summarize(history.records,input,selected) : {status:'unavailable'};
  };
}
