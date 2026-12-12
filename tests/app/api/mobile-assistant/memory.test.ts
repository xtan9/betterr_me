import { expect, it, vi } from 'vitest';
import { GET, POST } from '@/app/api/mobile/assistant/memory/route';
const mocks = vi.hoisted(() => ({ auth: vi.fn(), rpc: vi.fn() }));
vi.mock('@/lib/auth/native-request', () => ({ authenticateNativeRequest: mocks.auth }));
const id = '61300000-0000-4000-8000-000000000081';
const endpoint = 'https://www.betterr.me/api/mobile/assistant/memory';
it('requires a native owner and treats an inaccessible source as missing', async () => {
  mocks.auth.mockResolvedValueOnce(null).mockResolvedValueOnce({ client: { rpc: mocks.rpc } });
  mocks.rpc.mockResolvedValueOnce({ data: null, error: null });
  const request = new Request(endpoint + '?coachId=training&source=' + id);
  expect((await GET(request)).status).toBe(401);
  expect((await GET(request)).status).toBe(404);
  expect(mocks.rpc).toHaveBeenCalledWith('coach_memory_source', { p_coach: 'training', p_message: id });
});
it('preserves a concurrent correction and validates the forget command', async () => {
  mocks.auth.mockResolvedValue({ client: { rpc: mocks.rpc } });
  const read = {
    select: () => read,
    eq: () => read,
    maybeSingle: async () => ({ data: { updated_at: '2026-12-12T00:00:00Z' }, error: null }),
  };
  mocks.rpc.mockReturnValueOnce(read);
  const post = (content: string | null) =>
    new Request(endpoint, {
      method: 'POST',
      body: JSON.stringify({
        coachId: 'training',
        id,
        version: '2026-12-11T12:00:00Z',
        action: 'forget',
        content,
      }),
    });
  expect((await POST(post('unexpected'))).status).toBe(400);
  expect((await POST(post(null))).status).toBe(409);
});
