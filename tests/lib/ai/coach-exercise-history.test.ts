// @vitest-environment node
import {expect,it,vi} from 'vitest';
import type {SupabaseClient} from '@supabase/supabase-js';
import fixture from '@/tests/fixtures/train-history-contract.json';
import {exerciseHistoryReader,exerciseHistoryInput} from '@/lib/ai/coach-exercise-history';

const owner = fixture.record.ownerId;
const uuid = (n:number)=>'12345678-1234-4234-8234-'+String(n).padStart(12,'0');
const bench = fixture.completion.exercises[0].definition;
const work = (weightKg:number,reps:number,kind='working')=>({mode:'weight_reps',kind,weightKg,reps});
function entry(id:number,definition:unknown,performed:unknown[]) {
  return {id:uuid(id),definition,sets:performed.map((value,index)=>({id:uuid(id*100+index),performed:value}))};
}
function workout(id:number,entries:ReturnType<typeof entry>[],day='2026-10-24') {
  const workoutId = uuid(id);
  return {...fixture.record,id:workoutId,workoutDay:day,order:{day,id:workoutId,instant:fixture.record.order.instant},
    current:{kind:'recorded',document:{...fixture.completion,id:workoutId,time:{...fixture.completion.time,workoutDay:day},exercises:entries}}};
}
function setup(records:unknown[],selected?:{id:string;entries:string[]},ownerId=owner) {
  const rpc=vi.fn().mockResolvedValue({error:null,data:{protocolVersion:1,ownerId:owner,scope:{from:null,through:null},resolved:[],records,
    coverage:{complete:true,workoutCount:records.length,knownDurationCount:0,unknownDurationCount:records.length,knownDurationSeconds:'0',undatedWorkoutCount:0}}});
  return {read:exerciseHistoryReader({rpc} as unknown as SupabaseClient,ownerId,selected),rpc};
}
it('uses the selected entry and exact workout ordering, groups earlier repeated entries and keeps set kinds',async()=>{
  const newer=workout(5,[entry(55,bench,[work(20,20)])]);
  const current=workout(4,[entry(44,bench,[work(20,8),work(20,25,'warmup')]),entry(45,bench,[work(20,30)])]);
  const prior=workout(3,[entry(33,bench,[work(20,6),work(20,12,'drop')]),entry(34,bench,[work(20,7),work(20,10,'failure')])]);
  const {read}=setup([newer,current,prior],{id:current.id,entries:[uuid(44)]});
  expect(await read({name:null,limit:1})).toMatchObject({status:'complete',selectedWorkoutId:current.id,
    sessions:[{workoutId:current.id,setCount:2,workingSetCount:1},{workoutId:prior.id,setCount:4,workingSetCount:2}],
    comparisons:[{metric:'reps',at:{kind:'loadKg',value:20},values:[8,7]}]});
  expect(await setup([prior],{id:current.id,entries:[uuid(44)]}).read({name:null})).toMatchObject({status:'selection-unavailable'});
  expect(await setup([current],{id:current.id,entries:[uuid(999)]}).read({name:null})).toMatchObject({status:'selection-unavailable'});
});
it('requires a choice for homonyms, keeps conditions separate, and follows a renamed exercise by identity',async()=>{
  const custom={reference:{kind:'custom',ownerId:owner,exerciseId:uuid(1)},name:'杠铃卧推',equipment:'dumbbell',mode:'weight_reps',convention:'per-dumbbell'};
  const renamed={...custom,name:'旧名字'};
  const {read,rpc}=setup([workout(5,[entry(55,bench,[work(20,9)]),entry(56,custom,[work(10,8)])]),
    workout(4,[entry(45,renamed,[work(12,8)])])]);
  const choices=await read({name:'杠铃卧推'});
  expect(choices).toMatchObject({status:'choose-exercise',choices:[{convention:'barbell-total'},{convention:'per-dumbbell'}]});
  if (!('choices' in choices && choices.choices)) throw new Error('missing choices');
  expect(await read({name:'杠铃卧推',variantKey:choices.choices[1].variantKey})).toMatchObject({sessions:[{setCount:1},{setCount:1}],
    comparisons:[{metric:'loadKg',at:{kind:'reps',value:8},values:[10,12]}]});
  expect(await read({name:'杠铃卧推',variantKey:'invalid'})).toMatchObject({status:'choose-exercise'});
  expect(rpc).toHaveBeenCalledTimes(1);
});
it('returns matching sessions beyond the recent workout list and compares all sets even when display is capped',async()=>{
  const noise=workout(24,[entry(99,{...bench,catalogKey:'strength.other.v1',name:{en:'Other',zh:'其他'}},[work(40,2)])]);
  const records=[workout(25,[entry(95,bench,Array.from({length:21},(_,i)=>work(20,i+1)))]),
    ...Array.from({length:22},(_,i)=>({...noise,id:uuid(24-i),order:{...noise.order,id:uuid(24-i)},current:{...noise.current,document:{...noise.current.document,id:uuid(24-i)}}})),
    workout(1,[entry(10,bench,[work(20,2)])])];
  expect(await setup(records).read({name:'  bEnch  ',limit:2,loadKg:20})).toMatchObject({
    sessions:[{moreSets:true,workingSetCount:21},{moreSets:false,workingSetCount:1}],
    comparisons:expect.arrayContaining([{metric:'reps',at:{kind:'loadKg',value:20},values:[21,2]}])});
  expect(await setup(records).read({name:'杠铃卧推',loadKg:30})).toMatchObject({status:'complete',sessions:[]});
  expect(await setup(records).read({name:'跑步'})).toMatchObject({status:'not-found'});
  expect(exerciseHistoryInput.safeParse({name:'跑步',limit:6}).success).toBe(false);
});
it('keeps older legacy sets readable with unknown load convention and rejects unrelated nested owners',async()=>{
  const raw=workout(5,[]);
  const legacyEntry={id:uuid(55),workout_id:raw.id,exercise_id:uuid(6),exercise:{id:uuid(6),user_id:null,name:'Old press',exercise_type:'weight_reps',equipment:'machine'},
    sets:[{id:uuid(100),workout_exercise_id:uuid(55),set_type:'normal',weight_kg:'20',reps:'8',is_completed:true},
      {id:uuid(101),workout_exercise_id:uuid(55),set_type:'normal',weight_kg:'20',reps:'12',is_completed:false}]};
  const legacy=(row:unknown)=>({...raw,workoutDay:null,current:{kind:'legacy',record:{workout:{id:raw.id,user_id:owner},exercises:[row]}}});
  expect(await setup([legacy(legacyEntry)]).read({name:'Old press'})).toMatchObject({exercise:{convention:null},
    sessions:[{day:null,setCount:1,sets:[{weightKg:20,reps:8}]}],comparisons:[]});
  const foreign={...legacyEntry,exercise:{...legacyEntry.exercise,user_id:uuid(88),history_recorded_definition:bench}};
  expect(await setup([legacy(foreign)]).read({name:'卧推'})).toMatchObject({status:'not-found',incomplete:true});
  await expect(setup([raw],undefined,uuid(90)).read({name:'卧推'})).rejects.toThrow();
});
it('compares duration and bodyweight reps, added load and assistance with their own units, including zero',async()=>{
  for (const [index,params,metric,condition] of [
    [1,{reps:8},'reps',null],[2,{addedWeightKg:5,reps:8},'reps',{kind:'loadKg',value:5}],
    [3,{assistanceKg:0,reps:8},'reps',{kind:'assistanceKg',value:0}],[4,{durationSeconds:45},'durationSeconds',null],
  ] as const){
    const definition=fixture.completion.exercises[index].definition;
    const set={mode:definition.mode,kind:'working',...params};
    const {read}=setup([workout(2,[entry(20,definition,[set])]),workout(1,[entry(10,definition,[set])])]);
    expect(await read({name:definition.name.en})).toMatchObject({sessions:[{sets:[set]},{sets:[set]}],
      comparisons:expect.arrayContaining([{metric,at:condition,values:metric==='durationSeconds'?[45,45]:[8,8]}])});
  }
});
