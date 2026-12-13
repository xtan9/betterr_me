import { beforeEach, describe, expect, it, vi } from 'vitest';
import { GET, POST } from '@/app/api/mobile/habits/lifecycle/route';

const { authenticate, read, writes } = vi.hoisted(() => ({
  authenticate: vi.fn(),
  read: vi.fn(),
  writes: { graduate: vi.fn(), reactivate: vi.fn(), dismissGraduationNudge: vi.fn(), delete: vi.fn() },
}));
vi.mock('@/lib/auth/native-request', () => ({ authenticateNativeRequest: authenticate }));
vi.mock('@/lib/db/habits', () => ({ HabitsDB: class { getHabitsWithTodayStatus = read; } }));
vi.mock('@/lib/habits/writes', () => ({ createHabitWrites: () => writes }));

const url = 'https://example.test/api/mobile/habits/lifecycle';
const habitId = '12345678-1234-4234-8234-123456789012';
const submit = (action: string) => POST(new Request(url, { method: 'POST', body: JSON.stringify({ action, habitId }) }));
beforeEach(() => {
  vi.resetAllMocks();
  authenticate.mockResolvedValue({ userId: 'owner', client: {} });
});

describe('mobile habit lifecycle', () => {
  it('returns active web graduation suggestions for the requested local date', async () => {
    read.mockResolvedValue([
      { id: habitId, status: 'active', graduation_eligible: true },
      { id: 'formed', status: 'formed', graduation_eligible: true },
      { id: 'not-yet', status: 'active', graduation_eligible: false },
    ]);
    const response = await GET(new Request(url + '?date=2026-12-13'));
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ eligible: [habitId] });
    expect(read).toHaveBeenCalledWith('owner', '2026-12-13');
  });
  it('requires a signed in native account for reads and writes', async () => {
    authenticate.mockResolvedValue(null);
    expect((await GET(new Request(url + '?date=2026-12-13'))).status).toBe(401);
    expect((await submit('delete')).status).toBe(401);
    expect(read).not.toHaveBeenCalled();
    expect(writes.delete).not.toHaveBeenCalled();
  });
  it.each([
    ['graduate', 'graduate', 'graduated'],
    ['reactivate', 'reactivate', 'reactivated'],
    ['dismiss', 'dismissGraduationNudge', 'dismissed'],
    ['delete', 'delete', 'deleted'],
  ] as const)('routes %s to the matching web command for this owner', async (action, method, type) => {
    writes[method].mockResolvedValue({ type });
    expect((await submit(action)).status).toBe(204);
    expect(writes[method]).toHaveBeenCalledWith({ userId: 'owner', habitId });
    expect(Object.values(writes).flatMap(spy => spy.mock.calls)).toHaveLength(1);
  });
  it('distinguishes completed retries from stale or invalid state', async () => {
    writes.delete.mockResolvedValue({ type: 'not-found' });
    writes.graduate.mockResolvedValueOnce({ type: 'invalid-transition' }).mockResolvedValueOnce({ type: 'not-found' });
    expect((await submit('delete')).status).toBe(204);
    expect((await submit('graduate')).status).toBe(409);
    expect((await submit('graduate')).status).toBe(404);
    expect((await submit('other')).status).toBe(400);
  });
});
