// @vitest-environment node
import { generateText, Output } from 'ai';
import { describe, expect, it } from 'vitest';
import { coachInstructions } from '@/lib/ai/assistant-coaches';
import { coachRecallOutput, recallInstructions, type RecalledMessage } from '@/lib/ai/coach-recall';
import { z } from 'zod';
import { llmProvider, structuredOutputProviderOptions } from '@/lib/ai/provider';
import { DEFAULT_MODEL_ID } from '@/lib/ai/models';

describe.skipIf(process.env.COACH_MEMORY_LIVE !== '1')('live coach recall with synthetic history', () => {
  it('finds an earlier statement from a paraphrase and quotes the original without inventing a duration', async () => {
    if (!process.env.LLM_API_KEY)
      throw new Error('Configure the test LLM_API_KEY for the live coach evaluation');
    const question = '我之前说过周六周日能在健身房待多久吗？';
    const original: RecalledMessage = {
      id: '9a425a46-5be0-4f92-b4a1-372df70c57d6',
      conversation_id: 'c8c667be-d128-46b8-a98f-2170771b1fe2',
      sequence: 1,
      role: 'user',
      content: '下班后我一般只有四十分钟，周末可以练久一点。',
      created_at: '2026-08-01T19:00:00Z',
    };
    async function generate(evidence: RecalledMessage[], searched: boolean) {
      return (
        await generateText({
          model: llmProvider(process.env.LLM_MODEL || DEFAULT_MODEL_ID),
          output: Output.object({ schema: z.object({ message: z.string(), ...coachRecallOutput }) }),
          providerOptions: structuredOutputProviderOptions,
          maxOutputTokens: 1600,
          abortSignal: AbortSignal.timeout(45000),
          system: coachInstructions.training + '\n' + recallInstructions(evidence, searched, false),
          prompt: question,
        })
      ).output;
    }
    const search = (await generate([], false)).recallSearch;
    expect(search?.terms.some((term) => original.content.toLowerCase().includes(term.toLowerCase()))).toBe(
      true,
    );
    const answer = await generate([original], true);
    expect(answer.recallCitations).toContain(original.id);
    expect(answer.message).toContain('周末');
    expect(answer.message).toMatch(/没|未|具体|明确/);
    for (const quote of answer.recallQuotes ?? []) expect(original.content).toContain(quote.text);
  }, 100000);
});
