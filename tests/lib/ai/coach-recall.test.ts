import { afterEach, expect, it, vi } from 'vitest';
import type { SupabaseClient } from '@supabase/supabase-js';
import { coachSourceProof } from '@/lib/ai/coach-source-proof';
import { recallPage } from '@/lib/ai/coach-recall';
afterEach(() => vi.unstubAllEnvs());
it('accepts server-verified coach replies and user messages, locating matches near the end of a long original', async () => {
  vi.stubEnv('COACH_SOURCE_SIGNING_KEY', 'disposable-example');
  const content = 'Older entry. '.repeat(400) + 'Personal record for pull-ups.';
  const row = {
    id: '15abea05-2f7a-401f-a37b-4ab23854c74d',
    conversation_id: 'e81ea569-068a-404d-a50a-f35e36b63b50',
    request_id: '362a37c5-bedd-481a-89ac-0697bb9a634c',
    role: 'assistant',
    sequence: 5,
    content,
    created_at: '2026-12-12T00:00:00Z',
  };
  const origin = {
    owner: 'one',
    coach: 'training' as const,
    conversation: row.conversation_id,
    request: row.request_id,
    content,
  };
  const rows = [
    { ...row, coach_source_proof: coachSourceProof(origin) },
    row,
    { ...row, coach_source_proof: coachSourceProof({ ...origin, owner: 'other' }) },
    { ...row, coach_source_proof: coachSourceProof(origin, 'thread') },
    { ...row, role: 'user' },
  ];
  const client = { rpc: async () => ({ data: rows, error: null }) } as unknown as SupabaseClient;
  const result = await recallPage(
    client,
    'one',
    'training',
    { terms: ['pull-ups'], start: null, end: null },
    null,
  );
  expect(result.messages.map((item) => item.role)).toEqual(['assistant', 'user']);
  expect(result.messages.every((item) => item.content.includes('Personal record for pull-ups.'))).toBe(true);
});
