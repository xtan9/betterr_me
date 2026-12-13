import {assistantHistoryScope} from '@/lib/ai/assistant-coaches';
import {z} from 'zod';
import {authenticateNativeRequest} from '@/lib/auth/native-request';
import {hasTrainingCapture} from '@/lib/ai/training-capture';
import {hasRetiredCaptureItem,latestCaptureTurn} from '@/lib/ai/assistant-capture-context';
const headers={'Cache-Control':'no-store','Access-Control-Allow-Origin':'*','Access-Control-Allow-Headers':'Authorization, Content-Type','Access-Control-Allow-Methods':'GET, OPTIONS'};
const respond=(body:unknown,status=200)=>Response.json(body,{status,headers});
export function OPTIONS(){return new Response(null,{status:204,headers});}
export async function GET(request:Request){
 try{
  const params=new URL(request.url).searchParams;
  const parsed=z.object({coachId:assistantHistoryScope.optional(),conversationId:z.string().uuid().optional(),before:z.coerce.number().int().positive().safe().optional(),supportsTrainingPlans:z.literal('true').optional(),supportsWorkoutTargets:z.literal('true').optional()}).strict().safeParse(Object.fromEntries(params));
  if(!parsed.success)return respond({error:'invalid'},400);
  const auth=await authenticateNativeRequest(request);if(!auth)return respond({error:'unauthorized'},401);
  const {client,userId}=auth;
  let query=client.from('assistant_conversations').select('id').eq('user_id',userId);
  if(!parsed.data.coachId || parsed.data.coachId==='legacy')query=query.is('coach_id',null);
  else if(parsed.data.coachId)query=query.eq('coach_id',parsed.data.coachId);
  if(parsed.data.conversationId)query=query.eq('id',parsed.data.conversationId);
  const conversation=await query.order('last_message_at',{ascending:false}).limit(1).maybeSingle();
  if(conversation.error)return respond({error:'unavailable'},503);
  if(!conversation.data)return parsed.data.conversationId?respond({error:'not-found'},404):respond({conversationId:null,messages:[],before:null,planningSessionId:null});
  let history=client.from('assistant_messages').select('role,content,sequence,request_id').eq('user_id',userId).eq('conversation_id',conversation.data.id);
  if(parsed.data.before)history=history.lt('sequence',parsed.data.before);
  const messages=await history.order('sequence',{ascending:false}).limit(41);
  if(messages.error)return respond({error:'unavailable'},503);
  const page=(messages.data??[]).slice(0,40).reverse();
  const captureIds=page.filter(message=>message.role==='assistant'&&message.request_id).map(message=>message.request_id);
  const resolved=captureIds.length?await client.from('planner_ai_proposals').select('id,user_id,version,state,body,expires_at,outcome').eq('user_id',userId).in('state',['accepted','rejected']).in('id',captureIds):{data:[],error:null};
  if(resolved.error)return respond({error:'unavailable'},503);
  const receipts=resolved.data??[];
  const dismissed=new Set(receipts.filter(row=>row.state==='rejected'&&hasRetiredCaptureItem(row.body?.items)).map(row=>row.id));
  const visible=page.filter(message=>message.role!=='assistant'||!dismissed.has(message.request_id));
  const sources=new Map<string,unknown>();
  if(parsed.data.supportsWorkoutTargets && captureIds.length){
    const rows=await client.from('assistant_turns').select('id,sources:response->ui->exerciseSources').eq('user_id',userId).eq('conversation_id',conversation.data.id).in('id',captureIds);
    if(rows.error)return respond({error:'unavailable'},503);
    for(const row of rows.data??[])if(Array.isArray(row.sources)&&row.sources.length)sources.set(row.id,row.sources);
  }
  // Ordinary conversation does not resurrect a previous planning workflow.
  const workflow=await client.from('assistant_turns').select('response').eq('user_id',userId).eq('conversation_id',conversation.data.id).or('response->>intent.in.(capture,planning),response->planning->>sessionId.not.is.null').order('created_at',{ascending:false}).limit(1).maybeSingle();
  if(workflow.error)return respond({error:'unavailable'},503);
  // Restore the latest proposal using its current state, not the immutable response's old state.
  const turn=await client.from('assistant_turns').select('id,response').eq('user_id',userId).eq('conversation_id',conversation.data.id).not('response','is',null).order('created_at',{ascending:false}).limit(1).maybeSingle();
  if(turn.error)return respond({error:'unavailable'},503);
  const ui=turn.data?.response?.ui;
  if(parsed.data.supportsWorkoutTargets && ui?.workoutTarget){
    const receipt=await client.rpc('coach_target_receipt',{p_turn:turn.data!.id});
    if(receipt.error)return respond({error:'unavailable'},503);
    if(receipt.data)ui.workoutTargetSaved=receipt.data;
  }
  const capture=await latestCaptureTurn(client,userId,conversation.data.id);
  if(capture.error)return respond({error:'unavailable'},503);
  const proposal=capture.data?await client.from('planner_ai_proposals').select('*').eq('user_id',userId).eq('id',capture.data.id).maybeSingle():null;
  if(proposal?.error)return respond({error:'unavailable'},503);
  // Turn responses are immutable. Undo and later discovery advance the session
  // independently, so restoring its old response handle would make retries stale.
  const session=await client.from('planning_sessions').select('id,version,status,start_date,end_date,timezone,readiness,assumptions').eq('user_id',userId).eq('conversation_id',conversation.data.id).maybeSingle();
  if(session.error)return respond({error:'unavailable'},503);
  const current=session.data,planning=current&&['discovering','ready','drafted'].includes(current.status)?{sessionId:current.id,version:current.version,status:current.status,horizon:current.start_date?{startDate:current.start_date,endDate:current.end_date,timezone:current.timezone}:null,missing:Object.entries(current.readiness??{}).filter(([,state])=>state==='missing'||state==='partial').map(([key])=>key),assumptions:current.assumptions}:undefined;
  // Ownership remains useful after acceptance/cancellation: clients may still
  // have an undo or uncertain command for this session in their local cache.
  return respond({conversationId:conversation.data.id,messages:visible.map(({role,content,request_id})=>({role,content,...(request_id?{requestId:request_id}:{}),...(role==='assistant'&&sources.has(request_id)?{exerciseSources:sources.get(request_id)}:{})})),before:(messages.data?.length??0)>40?page[0].sequence:null,ui,planning,planningSessionId:current?.id??null,cancelledPlanningSessionId:current?.status==='cancelled'?current.id:undefined,proposal:parsed.data.supportsTrainingPlans||!hasTrainingCapture(proposal?.data)?proposal?.data??null:null,acceptedProposals:receipts.filter(value=>value.state==='accepted'&&(parsed.data.supportsTrainingPlans||!hasTrainingCapture(value))),activeWorkflow:workflow.data?.response?.planning?'planning':workflow.data?.response?.intent});
 }catch{return respond({error:'unavailable'},503);}
}
