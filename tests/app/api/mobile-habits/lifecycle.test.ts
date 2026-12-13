import { beforeEach, describe, expect, it, vi } from 'vitest';
import { GET, POST } from '@/app/api/mobile/habits/lifecycle/route';

const { authenticate, read, apply } = vi.hoisted(() => ({
  authenticate: vi.fn(), read: vi.fn(), apply: vi.fn(),
}));
vi.mock('@/lib/auth/native-request', () => ({ authenticateNativeRequest: authenticate }));
vi.mock('@/lib/db/habits', () => ({ HabitsDB: class {getHabitsWithTodayStatus = read;} }));
vi.mock('@/lib/habits/writes', () => ({ createHabitWrites: () => ({
  graduate: apply, reactivate: apply, dismissGraduationNudge: apply, delete: apply,
}) }));
const url = 'https://example.test/api/mobile/habits/lifecycle';
const habitId = '12345678-1234-4234-8234-123456789012';
beforeEach(() => { vi.resetAllMocks(); authenticate.mockResolvedValue({userId:'owner', client:{}}); });

describe('mobile habit lifecycle', () => {
  it('returns the same active graduation suggestions as the web for the requested local date', async () => {
    read.mockResolvedValue([
      {id:habitId, status:'active', graduation_eligible:true}, {id:'formed', status:'formed', graduation_eligible:true},
      {id:'not-yet', status:'active', graduation_eligible:false},
    ]);
    const res = await GET(new Request(url+'?date=2026-12-13'));
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({eligible:[habitId]});
    expect(read).toHaveBeenCalledWith('owner','2026-12-13');
  });
  it('requires the signed in native user before returning suggestions', async () => {
    authenticate.mockResolvedValue(null);
    expect((await GET(new Request(url+'?date=2026-12-13'))).status).toBe(401);
    expect(read).not.toHaveBeenCalled();
  });
  it.each([['graduate','graduated'],['reactivate','reactivated'],['dismiss','dismissed'],['delete','deleted']])('applies %s to the authenticated account', async (action,type) => {
    apply.mockResolvedValue({type});
    const res=await POST(new Request(url,{method:'POST',body:JSON.stringify({action,habitId})}));
    expect(res.status).toBe(204);
    expect(apply).toHaveBeenCalledWith({userId:'owner',habitId});
  });
});
