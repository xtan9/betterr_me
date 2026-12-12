import { z } from 'zod';
import { forgottenMemoryCopies } from '@/lib/ai/coach-forgetting';
import { llmProvider } from '@/lib/ai/provider';
import { AVAILABLE_MODELS, DEFAULT_MODEL_ID } from '@/lib/ai/models';
import { assistantCoach } from '@/lib/ai/assistant-coaches';
import { authenticateNativeRequest } from '@/lib/auth/native-request';

const headers = {
  'Cache-Control': 'no-store',
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'Authorization, Content-Type',
  'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
};
const respond = (body: unknown, status = 200) => Response.json(body, { status, headers });
const read = z
  .object({
    coachId: assistantCoach,
    source: z.string().uuid().optional(),
    offset: z.coerce.number().int().nonnegative().safe().default(0),
  })
  .strict();
const mutation = z
  .object({
    coachId: assistantCoach,
    id: z.string().uuid(),
    version: z.string().datetime({ offset: true }),
    action: z.enum(['edit', 'forget']),
    content: z.string().trim().min(1).max(1000).nullable(),
  })
  .strict()
  .refine((value) => (value.action === 'forget') === (value.content === null));
export function OPTIONS() {
  return new Response(null, { status: 204, headers });
}

export async function GET(request: Request) {
  const params = read.safeParse(Object.fromEntries(new URL(request.url).searchParams));
  if (!params.success) return respond({ error: 'invalid' }, 400);
  const { coachId, source, offset } = params.data;
  try {
    const auth = await authenticateNativeRequest(request);
    if (!auth) return respond({ error: 'unauthorized' }, 401);
    if (source) {
      const { data, error } = await auth.client.rpc('coach_memory_source', {
        p_coach: coachId,
        p_message: source,
      });
      if (error) return respond({ error: 'unavailable' }, 503);
      return data ? respond(data) : respond({ error: 'not-found' }, 404);
    }
    const { data, error } = await auth.client.rpc('coach_memory_profile', {
      p_coach: coachId,
      p_offset: offset,
    });
    return error ? respond({ error: 'unavailable' }, 503) : respond(data);
  } catch {
    return respond({ error: 'unavailable' }, 503);
  }
}

export async function POST(request: Request) {
  try {
    const raw = await request.text();
    if (raw.length > 8192) return respond({ error: 'invalid' }, 413);
    const params = mutation.safeParse(JSON.parse(raw));
    if (!params.success) return respond({ error: 'invalid' }, 400);
    const { coachId, id, version, action, content } = params.data;
    const auth = await authenticateNativeRequest(request);
    if (!auth) return respond({ error: 'unauthorized' }, 401);
    let copies: { id: string; version: string }[] = [];
    if (action === 'forget') {
      const selected = await auth.client
        .rpc('coach_memory_list', { p_coach: coachId })
        .select('id,content,updated_at')
        .eq('id', id)
        .maybeSingle();
      if (selected.error) return respond({ error: 'unavailable' }, 503);
      if (selected.data) {
        if (selected.data.updated_at !== version) return respond({ error: 'conflict' }, 409);
        const configured = process.env.LLM_MODEL;
        const model =
          configured && AVAILABLE_MODELS.some((model) => model.id === configured)
            ? configured
            : DEFAULT_MODEL_ID;
        copies = await forgottenMemoryCopies(
          auth.client,
          coachId,
          'Forget the selected memory.',
          selected.data.content,
          llmProvider(model),
          request.signal,
          id,
        );
      }
    }
    const { data, error } =
      action === 'forget'
        ? await auth.client.rpc('forget_coach_memory', {
            p_coach: coachId,
            p_id: id,
            p_version: version,
            p_copies: copies,
          })
        : await auth.client.rpc('change_coach_memory', {
            p_coach: coachId,
            p_id: id,
            p_version: version,
            p_action: action,
            p_content: content,
          });
    if (error) return respond({ error: 'unavailable' }, 503);
    if (data?.status === 'complete') return respond({ status: 'complete' });
    return respond(
      { error: data?.status ?? 'unavailable' },
      { invalid: 400, conflict: 409, 'not-found': 404 }[data?.status as string] ?? 503,
    );
  } catch (error) {
    return error instanceof SyntaxError
      ? respond({ error: 'invalid' }, 400)
      : respond({ error: 'unavailable' }, 503);
  }
}
