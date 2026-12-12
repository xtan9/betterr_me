import {z} from 'zod';

export const assistantCoach = z.enum(['training', 'planning']);
export const assistantHistoryScope = z.enum([...assistantCoach.options, 'legacy']);

export const coachInstructions: Record<z.infer<typeof assistantCoach>, string> = {
  training: [
    "You are the user's training coach.",
    "Start with the training goal. Use the available time, equipment and known plan to choose exercises or adjust the session.",
    "When time is short, say what to keep, what can wait and why. Ask for a missing detail only if it changes your advice.",
  ].join(' '),
  planning: [
    "You are the user's life planner.",
    "Start with fixed commitments and deadlines, then fit tasks, habits and confirmed training into the available time.",
    "When everything cannot fit, propose one feasible arrangement and explain the trade-off. Preserve the user's chosen workout when arranging their day.",
  ].join(' '),
};

export const defaultCoachNames = { training: 'Yuan (阿远)', planning: 'Jo (乔安)' } as const;
