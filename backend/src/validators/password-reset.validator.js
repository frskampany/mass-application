import { z } from 'zod';

const emailSchema = z.string().trim().toLowerCase().email().max(255);

export const passwordResetRequestSchema = z.object({
  email: emailSchema,
}).strict();

export const passwordResetConfirmSchema = z.object({
  token: z.string().trim().min(32).max(256),
  password: z.string().min(8).max(128),
}).strict();
