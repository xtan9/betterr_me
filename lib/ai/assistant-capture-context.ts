import type {SupabaseClient} from '@supabase/supabase-js';

/** Ordinary conversation must not erase the last material preview's identity. */
export function latestCaptureTurn(client:SupabaseClient,userId:string,conversationId:string){
 return client.from('assistant_turns').select('id,response').eq('user_id',userId).eq('conversation_id',conversationId)
  .eq('response->>intent','capture').not('response->proposal->body->items','eq','[]')
  .order('created_at',{ascending:false}).limit(1).maybeSingle();
}


/** Older persisted proposals can still contain actions that mobile no longer offers. */
export function hasRetiredCaptureItem(items: unknown): boolean {
 if(!Array.isArray(items))return false;
 return items.some(item=>item && (item.kind==='project-create'||item.kind==='project-edit'
  ||item.projectId||item.projectItemId||item.projectVersion
  ||(item.changes && typeof item.changes==='object'
   && ['project_id','projectId','projectItemId','expected_project_version'].some(key=>key in item.changes))));
}
