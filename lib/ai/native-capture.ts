import {randomUUID} from 'node:crypto';
import {z} from 'zod';
import {isValidLocalDate} from '@/lib/recurring-tasks/scheduling';
import {resolveTaskSchedule,timedTaskInput} from './timed-capture';
import {resolveTrainingCapture,trainingCaptureAction,type TrainingTemplateSummary} from './training-capture';
const civilDate=z.string().refine(isValidLocalDate,'Invalid civil date');
const taskFields=z.object({title:z.string().trim().min(1).max(100).optional(),estimate_minutes:z.number().int().min(1).max(2147483647).nullable().optional(),due_date:civilDate.nullable().optional()}).strict();
const captureAction=z.discriminatedUnion('kind',[
 z.object({kind:z.literal('task-create'),title:z.string().trim().min(1).max(100),estimateMinutes:z.number().int().min(1).max(2147483647).nullable(),dueDate:civilDate.nullable(),projectId:z.null().optional(),projectKey:z.null().optional(),schedule:timedTaskInput.nullable().optional().describe('Only for an explicitly requested one-time task with an exact start date and time. Null for ordinary untimed tasks. Keep scheduling words out of title; reservation duration is independent of estimateMinutes.')}).strict(),
 z.object({kind:z.literal('task-edit'),targetId:z.string().uuid(),changes:taskFields}).strict(),
 z.object({kind:z.literal('routine-create'),title:z.string().trim().min(1).max(100),date:civilDate,startTime:z.string().regex(/^([01]\d|2[0-3]):[0-5]\d$/),endTime:z.string().regex(/^([01]\d|2[0-3]):[0-5]\d$/),timezone:z.string().min(1).max(100),protected:z.boolean(),frequency:z.enum(['daily','weekly']),daysOfWeek:z.array(z.number().int().min(0).max(6)).max(7)}).strict(),
]);
export const captureOutput=z.object({message:z.string().max(8000),actions:z.array(captureAction).max(10)}).strict();
export const assistantCaptureOutput=captureOutput.extend({actions:z.array(z.discriminatedUnion('kind',[...captureAction.options,trainingCaptureAction])).max(10)});
export type CaptureContext={timezone:string;referenceAt?:number;supportsTimedTasks?:boolean;supportsTrainingPlans?:boolean;trainingTemplates?:TrainingTemplateSummary[];trainingTemplatesAvailable?:boolean;pastTimeConfirmed?:boolean;tasks:{id:string;title:string;version:string;estimate_minutes:number|null;due_date:string|null;project_id?:string|null}[]};
function captureItems(parsed:z.infer<typeof assistantCaptureOutput>,context:CaptureContext){
 const edited=new Set<string>();
 const items=parsed.actions.map(action=>{
  const id=randomUUID();
  if(action.kind==='training-create')return {id,kind:action.kind,changes:resolveTrainingCapture(action,context)};
  if(action.kind==='task-create'){
   return {id,kind:action.kind,changes:{title:action.title,estimate_minutes:action.estimateMinutes,due_date:action.dueDate},
    ...(action.schedule?{schedule:resolveTaskSchedule(action.schedule,action.estimateMinutes,context)}:{})};
  }
  if(action.kind==='routine-create'){
   new Intl.DateTimeFormat('en',{timeZone:action.timezone});
   if(action.endTime<=action.startTime||action.frequency==='weekly'&&(!action.daysOfWeek.length||new Set(action.daysOfWeek).size!==action.daysOfWeek.length))throw new Error('Invalid routine');
   return {id,kind:action.kind,changes:{title:action.title,date:action.date,startTime:action.startTime,endTime:action.endTime,timezone:action.timezone,protected:action.protected,
   rule:action.frequency==='daily'?{frequency:'daily',interval:1}:{frequency:'weekly',interval:1,days_of_week:action.daysOfWeek}}};
  }
  if(edited.has(action.targetId))throw new Error('Duplicate edit');edited.add(action.targetId);
  const task=context.tasks.find(row=>row.id===action.targetId);if(!task||!Object.keys(action.changes).length)throw new Error('Unknown task');
  return {id,kind:action.kind,targetId:task.id,expectedVersion:task.version,before:task,changes:action.changes};
 });
 return items;
}
export type CapturePreview={message:string;items:ReturnType<typeof captureItems>;contextVersion?:string};
export function buildCapturePreview(output:unknown,context:CaptureContext):CapturePreview{
 const parsed=assistantCaptureOutput.parse(output);
 return {message:parsed.message,items:captureItems(parsed,context)};
}

