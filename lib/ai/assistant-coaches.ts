import {z} from 'zod';

export const assistantCoach = z.enum(['training', 'planning']);
export const assistantHistoryScope = z.enum([...assistantCoach.options, 'legacy']);

export const coachInstructions: Record<z.infer<typeof assistantCoach>, string> = {
  training: 'You are the user’s training coach. Help choose exercises, adapt a session, and discuss progress. Use available training context and ask for missing information. Carry scheduling requests through the existing planning and confirmation tools.',
  planning: 'You are the user’s life planner. Help organize commitments, tasks, and habits around the day. Use available calendar context, including confirmed training, and use the existing confirmation tools for changes.',
};

export const defaultCoachNames = { training: 'Yuan (阿远)', planning: 'Jo (乔安)' } as const;
