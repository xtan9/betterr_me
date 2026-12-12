import { createHmac, timingSafeEqual } from 'node:crypto';
import type { CoachId } from './coach-recall';

type Origin = { owner: string; coach: CoachId; conversation: string; request: string; content: string };
export function coachSourceProof(origin: Origin, scope: 'recall' | 'thread' = 'recall'): string | null {
  // Only the server can attest that this reply was generated without external
  // Google data. The user JWT continues to authorize every database operation.
  return signCoachData([
    'betterrme.coach.source.v1',
    scope,
    origin.owner,
    origin.coach,
    origin.conversation,
    origin.request,
    origin.content,
  ]);
}
export function signCoachData(payload: string[]): string | null {
  const key = process.env.COACH_SOURCE_SIGNING_KEY || process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!key) return null;
  return createHmac('sha256', key).update(JSON.stringify(payload)).digest('hex');
}
export function verifiedCoachSource(
  origin: Origin,
  proof: unknown,
  scope: 'recall' | 'thread' = 'recall',
): boolean {
  if (typeof proof !== 'string' || !/^[a-f0-9]{64}$/.test(proof)) return false;
  const expected = coachSourceProof(origin, scope);
  return !!expected && timingSafeEqual(Buffer.from(expected, 'hex'), Buffer.from(proof, 'hex'));
}
