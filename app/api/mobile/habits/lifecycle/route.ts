import { z } from 'zod';
import { authenticateNativeRequest } from '@/lib/auth/native-request';
import { HabitsDB } from '@/lib/db/habits';
import { createHabitWrites } from '@/lib/habits/writes';
import { log } from '@/lib/logger';

const headers = {
  'Cache-Control': 'no-store',
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'Authorization, Content-Type',
  'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
};
const command = z.object({
  action: z.enum(['graduate', 'reactivate', 'dismiss', 'delete']),
  habitId: z.string().uuid(),
}).strict();
const failure = (status: number) => Response.json({ error: status }, { status, headers });
export function OPTIONS() { return new Response(null, { status: 204, headers }); }

export async function GET(request: Request) {
  try {
    const auth = await authenticateNativeRequest(request);
    if (!auth) return failure(401);
    const date = z.string().date().safeParse(new URL(request.url).searchParams.get('date'));
    if (!date.success) return failure(400);
    const habits = await new HabitsDB(auth.client).getHabitsWithTodayStatus(auth.userId, date.data);
    const eligible = habits.filter(habit => habit.status === 'active' && habit.graduation_eligible).map(habit => habit.id);
    return Response.json({ eligible }, { headers });
  } catch (error) {
    log.error('[mobile/habits] read graduation suggestions', error);
    return failure(500);
  }
}

export async function POST(request: Request) {
  try {
    const auth = await authenticateNativeRequest(request);
    if (!auth) return failure(401);
    const parsed = command.safeParse(await request.json().catch(() => null));
    if (!parsed.success) return failure(400);
    const { action, habitId } = parsed.data;
    const writes = createHabitWrites(auth.client);
    const method = action === 'dismiss' ? 'dismissGraduationNudge' : action;
    const outcome = await writes[method]({ userId: auth.userId, habitId });
    if (outcome.type === 'invalid-transition') return failure(409);
    // A retry after the acknowledgement was lost may already be at the destination.
    if (outcome.type === 'not-found' && action !== 'delete') return failure(404);
    return new Response(null, { status: 204, headers });
  } catch (error) {
    log.error('[mobile/habits] change lifecycle', error);
    return failure(500);
  }
}
