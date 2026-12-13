import type { ToolSet } from 'ai';
import type { SupabaseClient } from '@supabase/supabase-js';
import { z } from 'zod';
import { historyDay } from '@/lib/validations/train-history';
import { getLocalDateInTimeZone } from '@/lib/recurring-tasks/scheduling';

const action = z.enum([
  'done',
  'skip',
  'urge',
  'avoided',
  'occurred',
  'closeDay',
]);
const habitReview = z.object({
  kind: z.literal('habit'),
  habitId: z.string().uuid(),
  name: z.string(),
  date: historyDay,
  action,
  entryId: z.string().uuid(),
  dayVersion: z.string().nullable(),
  dayOutcome: z.enum(['met', 'over']).optional(),
});
const nightReview = z.object({
  kind: z.literal('night'),
  date: historyDay,
  time: z.string().regex(/^([01]\d|2[0-3]):[0-5]\d$/),
  field: z.enum(['bedtime', 'wake', 'alarm']),
  timezone: z.string(),
});
type Review = z.infer<typeof habitReview> | z.infer<typeof nightReview>;
type Read = <T>(
  work: () => Promise<T>,
) => Promise<T | { status: 'limit-reached' | 'unavailable' }>;

export function coachRecordTools(
  client: SupabaseClient,
  owner: string,
  context: { timezone: string; referenceAt?: number },
  read: Read,
  options: {
    allowReview: boolean;
    requestId: string;
    prior: unknown;
    habitZone: string;
    selectedExercise?: { id: string; entries: string[] };
  },
) {
  let review: Review | undefined;
  let sequence = 0;
  const previous = habitReview.safeParse(options.prior);
  const habits = new Map<
    string,
    {
      id: string;
      name: string;
      tracking_mode: string;
      tracking_start: string | null;
      created_at: string;
    }
  >();
  const today = getLocalDateInTimeZone(
    new Date(context.referenceAt ?? Date.now()),
    options.habitZone,
  );
  const tools: ToolSet = {
    findHabits: {
      description:
        'Find active BetterRMe habits by all or part of their name. If several match, clarify. Date-sensitive habit logs use the returned account timezone and today.',
      inputSchema: z.object({ name: z.string().max(150) }).strict(),
      execute: ({ name }: { name: string }) =>
        read(async () => {
          const { data, error } = await client
            .from('habits')
            .select(
              'id,name,tracking_mode,tracking_start,created_at,occurrence_limit',
            )
            .eq('user_id', owner)
            .eq('status', 'active')
            .ilike('name', '%' + name.replace(/[\\%_*]/g, '\\$&') + '%')
            .order('id')
            .limit(21);
          if (error || !data) throw new Error('Habit search unavailable');
          const matches = data.slice(0, 20);
          for (const habit of matches) habits.set(habit.id, habit);
          return {
            habits: matches,
            more: data.length > 20,
            timezone: options.habitZone,
            today,
          };
        }),
    },
    readHabitDays: {
      description:
        'Read an owner habit and the requested day of recorded outcomes and moment counts starting on the requested date. Ask for 2–7 days only for an explicit multi-day question. Missing days have no recorded outcome.',
      inputSchema: z
        .object({
          habitId: z.string().uuid(),
          from: historyDay,
          days: z.number().int().min(1).max(7).nullable().optional(),
        })
        .strict(),
      execute: ({
        habitId,
        from,
        days,
      }: {
        habitId: string;
        from: string;
        days?: number | null;
      }) =>
        read(async () => {
          const end = new Date(from + 'T12:00:00Z');
          end.setUTCDate(end.getUTCDate() + (days ?? 1) - 1);
          const [habit, logs] = await Promise.all([
            client
              .from('habits')
              .select(
                'name,tracking_mode,occurrence_limit,tracking_start,frequency',
              )
              .eq('user_id', owner)
              .eq('id', habitId)
              .maybeSingle(),
            client
              .from('habit_logs')
              .select(
                'logged_date,completed,skipped,over_limit_confirmed,moments',
              )
              .eq('user_id', owner)
              .eq('habit_id', habitId)
              .gte('logged_date', from)
              .lte('logged_date', end.toISOString().slice(0, 10))
              .order('logged_date'),
          ]);
          if (habit.error || logs.error || !logs.data)
            throw new Error('Habit records unavailable');
          if (!habit.data) return { status: 'not-found' };
          return {
            habit: habit.data,
            timezone: options.habitZone,
            today,
            days: logs.data.map(({ moments, ...day }) => ({
              ...day,
              counts: Object.fromEntries(
                ['urge', 'avoided', 'occurred'].map((k) => [
                  k,
                  moments.filter((m: { kind: string }) => m.kind === k).length,
                ]),
              ),
            })),
          };
        }),
    },
  };
  if (options.allowReview)
    Object.assign(tools, {
      prepareHabitEntry: {
        description:
          'Prepare one explicit habit log for confirmation. Use findHabits first to identify the habit. An urge resisted is one avoided moment. done/skip are build-habit outcomes. closeDay explicitly closes a reduce/quit day, preserving the recorded count and reporting whether the goal was met. For a correction to the immediately preceding habit suggestion set revisePrevious true, including a change of day. Do not treat an independent second occurrence as a correction.',
        inputSchema: z
          .object({
            habitId: z.string().uuid(),
            date: historyDay,
            action,
            revisePrevious: z.boolean(),
          })
          .strict(),
        execute: (input: {
          habitId: string;
          date: string;
          action: z.infer<typeof action>;
          revisePrevious: boolean;
        }) => {
          const generation = ++sequence;
          review = undefined;
          return read(async () => {
            const { data: habit, error } = await client
              .from('habits')
              .select(
                'id,name,tracking_mode,tracking_start,created_at,occurrence_limit',
              )
              .eq('user_id', owner)
              .eq('id', input.habitId)
              .eq('status', 'active')
              .maybeSingle();
            if (error) throw new Error('Habit unavailable');
            if (
              !habit ||
              (!habits.has(habit.id) && previous.data?.habitId !== habit.id)
            )
              return { status: 'identify-habit' };
            if (
              input.date > today ||
              input.date <
                (habit.tracking_start ??
                  getLocalDateInTimeZone(
                    new Date(habit.created_at),
                    options.habitZone,
                  ))
            )
              return { status: 'invalid-day', today };
            if (
              (habit.tracking_mode === 'build') !==
              ['done', 'skip'].includes(input.action)
            )
              return { status: 'incompatible-action' };
            if (
              input.revisePrevious &&
              (!previous.success || previous.data.habitId !== habit.id)
            )
              return { status: 'clarify-correction' };
            const day = await client
              .from('habit_logs')
              .select('updated_at,moments')
              .eq('user_id', owner)
              .eq('habit_id', habit.id)
              .eq('logged_date', input.date)
              .maybeSingle();
            if (day.error) throw new Error('Habit day unavailable');
            const over =
              input.action === 'closeDay' &&
              (day.data?.moments ?? []).filter(
                (m: { kind: string }) => m.kind === 'occurred',
              ).length > (habit.occurrence_limit ?? 0);
            if (over && habit.tracking_mode === 'quit')
              return { status: 'goal-exceeded' };
            if (
              input.revisePrevious &&
              input.action === 'closeDay' &&
              previous.data?.action !== 'closeDay' &&
              previous.data?.date === input.date
            )
              return { status: 'clarify-correction' };
            if (generation !== sequence) return { status: 'superseded' };
            review = {
              kind: 'habit',
              habitId: habit.id,
              name: habit.name,
              dayVersion: day.data?.updated_at ?? null,
              ...(input.action === 'closeDay'
                ? { dayOutcome: over ? ('over' as const) : ('met' as const) }
                : {}),
              date: input.date,
              action: input.action,
              entryId:
                input.revisePrevious && previous.success
                  ? previous.data.entryId
                  : options.requestId,
            };
            return { status: 'ready-for-review', review };
          });
        },
      },
      prepareNightClock: {
        description:
          'Prepare a single dated sleep interval on the phone. For bedtime use the bedtime date, for wake or alarm use the wake date. Use alarm only when asked to ring/wake the user. Ask when after-midnight wording leaves the intended morning uncertain, or when another timezone was requested. The phone verifies the interval, permissions and actual installation on confirmation.',
        inputSchema: nightReview
          .pick({ date: true, field: true, time: true })
          .strict(),
        execute: (
          input: Pick<z.infer<typeof nightReview>, 'field' | 'time' | 'date'>,
        ) => {
          sequence++;
          review = undefined;
          return read(async () => {
            review = { kind: 'night', ...input, timezone: context.timezone };
            return { status: 'ready-for-review', review };
          });
        },
      },
    } satisfies ToolSet);
  return {
    tools,
    review: () => review,
    reset: () => {
      sequence++;
      review = undefined;
    },
  };
}
