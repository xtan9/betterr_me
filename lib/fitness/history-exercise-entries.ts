import { z } from 'zod';
import { EQUIPMENT, EXERCISE_TYPES } from '@/lib/constants/enums';
import { exerciseIdSchema } from '@/lib/validations/train-exercises';
import type { HistoryRecord } from '@/lib/validations/train-history';
import { recordedExerciseDefinitionSchema } from '@/lib/validations/workout-definition';
import { recordedPerformedSchema, type CapturedDefinition } from '@/lib/validations/workout-recording';
import { historyNumber } from './history-compat';

const legacyDefinition = z.object({
  reference: z.discriminatedUnion('kind', [
    z.object({kind:z.literal('custom'),exerciseId:exerciseIdSchema,ownerId:exerciseIdSchema}),
    z.object({kind:z.literal('preset'),exerciseId:exerciseIdSchema}),
  ]),
  name:z.string(), equipment:z.enum(EQUIPMENT), mode:z.enum(EXERCISE_TYPES), convention:z.null(),
});
export type HistoryDefinition = CapturedDefinition | z.infer<typeof legacyDefinition>;
export type NativePerformance = z.infer<typeof recordedPerformedSchema>;
const measurementColumns = {weightKg:'weight_kg',reps:'reps',durationSeconds:'duration_seconds',distanceMeters:'distance_meters',rpe:'rpe'} as const;
type Measurements = Partial<Record<keyof typeof measurementColumns,number>>;
export type HistoricalPerformance = (NativePerformance & {rpe?:number}) | ({mode:'logged';kind:NativePerformance['kind']} & Measurements);
type Exercise = {id:string;definition:HistoryDefinition;sets:{id:string;performed:HistoricalPerformance}[]};

export function recordedLoad(set:HistoricalPerformance) {
  if ('weightKg' in set) return set.weightKg ?? null;
  if ('addedWeightKg' in set) return set.addedWeightKg;
  if ('assistanceKg' in set) return set.assistanceKg;
  return null;
}

function legacyPerformance(set:Record<string,unknown>, definition:HistoryDefinition):HistoricalPerformance | null {
  const kind = set.set_type==='normal' ? 'working' : set.set_type;
  if (kind!=='working' && kind!=='warmup' && kind!=='drop' && kind!=='failure') return null;
  const fields:Measurements = {};
  for (const [key,column] of Object.entries(measurementColumns)) {
    if (set[column]==null) continue;
    const value = historyNumber(set[column]);
    if (value===null) return null;
    fields[key as keyof Measurements] = value;
  }
  if (!Object.keys(fields).length) return null;
  const logged = {mode:'logged',kind,...fields} as const;
  if (definition.convention===null) return logged;
  const {weightKg,rpe,...rest} = fields;
  const loadField = definition.mode==='weighted_bodyweight' ? 'addedWeightKg' : definition.mode==='assisted_bodyweight' ? 'assistanceKg' : 'weightKg';
  // The strict schema only admits the dimensions actually defined by this mode.
  // A mixed import can still expose every recorded field as an unranked set.
  const typed = recordedPerformedSchema.safeParse({kind,mode:definition.mode,...rest,...(weightKg!==undefined && {[loadField]:weightKg})});
  return typed.success ? {...typed.data,...(rpe!==undefined && {rpe})} : logged;
}

function legacyExercise(entry:Record<string,unknown>, row:HistoryRecord):Exercise | null {
  const raw = entry.exercise as Record<string,unknown> | null;
  if (!raw || entry.workout_id!==row.id || raw.id!==entry.exercise_id || (raw.user_id!==null && raw.user_id!==row.ownerId)
    || typeof entry.id!=='string' || !Array.isArray(entry.sets)) return null;
  const reference = raw.user_id===null ? {kind:'preset',exerciseId:raw.id} : {kind:'custom',exerciseId:raw.id,ownerId:raw.user_id};
  const parsed = raw.history_recorded_definition==null
    ? legacyDefinition.safeParse({reference,name:raw.name,equipment:raw.equipment,mode:raw.exercise_type,convention:null})
    : recordedExerciseDefinitionSchema.safeParse(raw.history_recorded_definition);
  if (!parsed.success || parsed.data.mode!==raw.exercise_type) return null;
  const definition = parsed.data;
  if ('reference' in definition && (definition.reference.exerciseId!==raw.id
    || (definition.reference.kind==='custom' ? definition.reference.ownerId!==raw.user_id : raw.user_id!==null))) return null;
  if ('catalogKey' in definition && (raw.user_id!==null || definition.catalogKey!==raw.catalog_key)) return null;
  const sets:Exercise['sets'] = [];
  for (const set of entry.sets) {
    if (!set || set.workout_exercise_id!==entry.id || set.is_completed!==true || typeof set.id!=='string') continue;
    const performed = legacyPerformance(set,definition);
    if (performed) sets.push({id:set.id,performed});
  }
  return {id:entry.id,definition,sets};
}

export function historyExerciseEntries(row:HistoryRecord):Exercise[] {
  if (row.state!=='alive') return [];
  if (row.current?.kind==='recorded') return row.current.document.exercises.map(({id,definition,sets})=>({
    id,definition,sets:sets.map(({id:setId,performed})=>({id:setId,performed:'mode' in performed ? performed : {mode:'weight_reps',...performed}})),
  }));
  if (row.current?.kind!=='legacy') return [];
  return row.current.record.exercises.flatMap(raw=>{
    const entry = legacyExercise(raw,row);
    return entry ? [entry] : [];
  });
}
