import { z } from 'zod';

export const recordedSetKindSchema = z.enum(['working', 'warmup', 'failure', 'drop']);
