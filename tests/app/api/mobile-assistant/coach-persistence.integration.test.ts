// @vitest-environment node
import { randomUUID } from 'node:crypto';
import { SignJWT } from 'jose';
import { createClient } from '@supabase/supabase-js';
import { expect, it, vi } from 'vitest';
const mocks = vi.hoisted(() => ({ auth: vi.fn(), generate: vi.fn() }));
vi.mock('@/lib/auth/native-request', () => ({ authenticateNativeRequest: mocks.auth }));
vi.mock('ai', () => ({ generateText: mocks.generate, streamText: vi.fn(), Output: { object: vi.fn() } }));
import { POST } from '@/app/api/mobile/assistant/route';
import { GET, POST as change } from '@/app/api/mobile/assistant/memory/route';

const root = process.env.ASSISTANT_TEST_REST_URL;
it.skipIf(!root)(
  'restores original words and a manual correction on a fresh client, then forgets across threads',
  async () => {
    if (root !== 'http://127.0.0.1:55443') throw new Error('Disposable PostgREST required');
    const owner = '61600000-0000-0000-0000-000000000001';
    const token = await new SignJWT({ role: 'authenticated' })
      .setProtectedHeader({ alg: 'HS256' })
      .setSubject(owner)
      .setExpirationTime('1h')
      .sign(new TextEncoder().encode('phase-a-disposable-verification-only-secret'));
    const newClient = () =>
      createClient(root, 'fixture', {
        global: {
          headers: { Authorization: 'Bearer ' + token },
          fetch: (url, options) => fetch(String(url).replace('/rest/v1', ''), options),
        },
        auth: { persistSession: false, autoRefreshToken: false },
      });
    let client = newClient();
    mocks.auth.mockImplementation(async () => ({ userId: owner, client }));
    vi.stubEnv('LLM_API_KEY', 'local-fixture');
    vi.stubEnv('COACH_SOURCE_SIGNING_KEY', 'local-fixture-source-key');
    const output = {
      intent: 'conversation',
      message: 'Noted.',
      planning: null,
      nextActionWindow: null,
      actions: [],
      memoryUpdates: [],
    };
    const tag = randomUUID();
    const spoken = 'Weekends can run longer. ' + tag;
    const pref = {
      operation: 'upsert',
      kind: 'preference',
      key: tag,
      content: 'Up to forty minutes on weekdays',
      confidence: 1,
      temporality: 'durable',
    };
    async function send(coach: string, content: string, conversationId?: string) {
      const response = await POST(
        new Request('http://localhost/api/mobile/assistant', {
          method: 'POST',
          body: JSON.stringify({
            coachId: coach,
            requestId: randomUUID(),
            conversationId,
            locale: 'en',
            consent: true,
            messages: [{ role: 'user', content }],
          }),
        }),
      );
      const body = await response.json();
      expect(response.status, JSON.stringify(body)).toBe(200);
      return body;
    }
    mocks.generate.mockResolvedValue({ output });
    const first = await send('training', spoken);
    const source = (
      await client
        .from('assistant_messages')
        .select('id')
        .eq('conversation_id', first.conversationId)
        .eq('role', 'user')
        .single()
    ).data!.id;
    // Populate a long existing thread using its normal preparation RPC.
    for (let i = 0; i < 41; i++) {
      const { data } = await client.rpc('assistant_begin_turn', {
        p_id: randomUUID(),
        p_conversation_id: first.conversationId,
        p_new: false,
        p_fingerprint: 'b'.repeat(64),
        p_messages: [{ role: 'user', content: 'Session note ' + i }],
        p_coach_id: 'training',
      });
      expect(data.status).toBe('prepared');
    }
    mocks.generate.mockResolvedValueOnce({ output: { ...output, memoryUpdates: [pref] } });
    await send('training', 'On weekdays I can train for forty minutes.');
    const duplicate = 'I can fit two twenty-minute blocks on a work night.';
    await send('training', duplicate);
    await send('training', 'Please plan my warm-up.');
    client = newClient();
    mocks.generate
      .mockResolvedValueOnce({
        output: { ...output, recallSearch: { terms: [tag], start: null, end: null } },
      })
      .mockResolvedValueOnce({
        output: { ...output, message: 'You said weekends could run longer.', recallCitations: [source] },
      });
    expect((await send('training', 'What did I say about Saturdays?')).ui.memorySources).toEqual([source]);
    async function read(query: string) {
      return GET(new Request('http://localhost/api/mobile/assistant/memory?' + query));
    }
    const original = await (await read('coachId=training&source=' + source)).json();
    expect(original.messages.find((m: { id: string }) => m.id === source).content).toBe(spoken);
    expect((await read('coachId=planning&source=' + source)).status).toBe(404);
    const list = async () =>
      (await (await read('coachId=training')).json()) as {
        id: string;
        content: string;
        updated_at: string;
      }[];
    const item = (await list()).find((row) => row.content === pref.content)!;
    const mutate = (action: string, content: string | null, version: string) =>
      change(
        new Request('http://localhost/api/mobile/assistant/memory', {
          method: 'POST',
          body: JSON.stringify({ coachId: 'training', id: item.id, action, content, version }),
        }),
      );
    expect((await mutate('edit', 'Up to sixty minutes on weekdays', item.updated_at)).status).toBe(200);
    client = newClient();
    const edited = (await list()).find((row) => row.id === item.id)!;
    expect(edited.content).toContain('sixty');
    expect((await mutate('forget', null, item.updated_at)).status).toBe(409);
    expect((await mutate('forget', null, edited.updated_at)).status).toBe(200);
    client = newClient();
    expect((await list()).some((row) => row.id === item.id)).toBe(false);
    let checkedDuplicate = false;
    mocks.generate.mockImplementation((options) => {
      if (options.system.startsWith('Classify data')) {
        const entries = JSON.parse(options.prompt).entries as string[];
        if (entries.includes(duplicate)) checkedDuplicate = true;
        return {
          output: { unrelated: entries.flatMap((entry, index) => (entry === duplicate ? [] : [index])) },
        };
      }
      expect(options.system).not.toContain(duplicate);
      return { output: { ...output, message: 'How much time do you have today?' } };
    });
    await send('training', 'How long did I say I had on a work night?');
    expect(checkedDuplicate).toBe(true);
    expect((await client.from('coach_filter_receipts').select('token').limit(1)).data).toHaveLength(1);
    expect((await client.rpc('coach_forget_rules', { p_coach: 'planning', p_offset: 0 })).data).toEqual([]);
  },
);
