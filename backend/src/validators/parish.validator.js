import { z } from 'zod';

export const parishIdParamSchema = z.object({
  parishId: z.string().uuid('Invalid parish ID'),
});

export const createParishSchema = z.object({
  name: z.string().trim().min(1).max(150),
}).strict();

export const updateParishSchema = z.object({
  name: z.string().trim().min(1).max(150).optional(),
  status: z.enum(['active', 'inactive']).optional(),
}).strict().refine((value) => Object.keys(value).length > 0, {
  message: 'At least one parish field must be provided',
});

export const invitationIdParamSchema = z.object({
  id: z.string().uuid('Invalid invitation ID'),
});
