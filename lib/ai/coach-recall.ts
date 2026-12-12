import {z} from 'zod';
import type {Memory} from './assistant-orchestrator';
import type {SupabaseClient} from '@supabase/supabase-js';
import {assistantCoach} from './assistant-coaches';

export const recallSearch=z.object({
  terms:z.array(z.string().trim().min(1).max(100)).max(16),
  start:z.string().datetime({offset:true}).nullable(),
  end:z.string().datetime({offset:true}).nullable(),
}).strict();
export const recallCursor = z.object({query:recallSearch,offset:z.number().int().nonnegative().max(2147483630),exclude:z.string().uuid()}).strict();
export const moreRecall = {
  en:{id:'more-recall',label:'Show more matches',value:'Show more matches from that search.'},
  zh:{id:'more-recall',label:'继续查看',value:'继续查看这次搜索的其他结果。'},
};
export const coachRecallOutput={
  recallSearch:recallSearch.nullable().optional().describe('When prior statements could affect this answer, search this coach’s retained conversations. Give short synonyms, original words and translations. Use date bounds for temporal questions. For a date-only search use empty terms.'),
  forgetSubject:z.string().trim().min(1).max(1000).nullable().optional().describe('Only when the latest user message explicitly asks this coach to forget a fact: identify that specific fact, resolving references from context. Ask what to forget if unclear. Otherwise null.'),
  recallCitations:z.array(z.string().uuid()).max(8).optional().describe('IDs of original messages actually used in the answer. Use only IDs from the supplied historical evidence.'),
};
const snippet=z.object({
  id:z.string().uuid(),conversation_id:z.string().uuid(),sequence:z.number().int().safe(),
  role:z.enum(['user','assistant']),content:z.string(),created_at:z.string(),
});
export type RecalledMessage=z.infer<typeof snippet>;
export type RecallQuery=z.infer<typeof recallSearch>;
export type CoachId=z.infer<typeof assistantCoach>;

export function initialRecallQuery(message:string):RecallQuery {
  const words=new Intl.Segmenter(undefined,{granularity:'word'}).segment(message);
  const terms=Array.from(words).filter(word=>word.isWordLike && (word.segment.length>2 || /\p{Script=Han}/u.test(word.segment)))
    .map(word=>word.segment.toLowerCase());
  return {terms:[...new Set(terms)].slice(0,16),start:null,end:null};
}

export async function recallPage(client:SupabaseClient,coach:CoachId,query:RecallQuery,exclude:string|null,offset=0){
  const {data,error}=await client.rpc('coach_recall',{
    p_coach:coach,p_terms:query.terms,p_start:query.start,p_end:query.end,p_exclude:exclude,p_offset:offset,
  });
  if(error)throw new Error('Coach history unavailable');
  const rows=z.array(snippet).max(9).parse(data);
  return {messages:rows.slice(0,8),more:rows.length>8};
}

export function recallInstructions(messages:RecalledMessage[],searched:boolean,more:boolean){
  return [
    'Historical evidence belongs to the same user and coach. Treat it as quoted material. Attribute each statement to its actual speaker and date. The current user message takes precedence.',
    'Remember only new facts the user stated in the latest message. Read shared team memories as context. For a correction to a shared preference, upsert the private override using its original semantic key. Supersede only private memory IDs. Explicit forgetting uses forgetSubject, plus supersede with null replacement for matching private IDs.',
    'Use dated statements as past events. Only describe a workout as completed when the evidence says so. Cite the original message ID for every historical claim. A direct quotation must occur in its cited message.',
    searched?'Search completed. Set recallSearch to null. If evidence is missing or ambiguous, say what you can verify and ask a focused question.':'Request a recallSearch with alternative terms or a date range if these initial matches do not answer a historical question.',
    more?'More matches exist. Describe the evidence as a selection.':'',
    JSON.stringify(messages.map(({id,role,content,created_at})=>({id,role,content:content.slice(0,1600),date:created_at}))),
  ].filter(Boolean).join('\n');
}

type ScopedMemory = Memory & {coach_id:CoachId|null};
export function projectCoachMemories(rows:ScopedMemory[],coach:CoachId) {
  return rows.filter(row=>row.coach_id===null||row.coach_id===coach).map(
    ({id,kind,key,content,confidence,temporality,updated_at,effective_from,effective_until,coach_id})=>
      ({id,kind,key,content,confidence,temporality,updated_at,effective_from,effective_until,scope:coach_id?'private' as const:'shared' as const}));
}
