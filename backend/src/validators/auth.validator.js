import { z } from 'zod';

const emailSchema = z
  .string({ error: (issue) => issue.input === undefined ? 'Email is required' : 'Email must be a string' })
  .trim()
  .toLowerCase()
  .email('Invalid email address')
  .max(255, 'Email must be at most 255 characters');

const passwordSchema = z
  .string({ error: (issue) => issue.input === undefined ? 'Password is required' : 'Password must be a string' })
  .min(8, 'Password must be at least 8 characters long')
  .max(128, 'Password must be at most 128 characters');

export const registerSchema = z.object({
  name: z
    .string({ error: (issue) => issue.input === undefined ? 'Name is required' : 'Name must be a string' })
    .trim()
    .min(1, 'Name is required')
    .max(150, 'Name must be at most 150 characters'),
  email: emailSchema,
  password: passwordSchema,
  invitationToken: z.string().min(40).max(128),
}).strict();

export const loginSchema = z.object({
  email: emailSchema,
  password: z
    .string({ error: (issue) => issue.input === undefined ? 'Password is required' : 'Password must be a string' })
    .min(1, 'Password is required')
    .max(128, 'Password must be at most 128 characters'),
});

export const refreshSchema = z.object({
  refreshToken: z
    .string({ error: (issue) => issue.input === undefined ? 'Refresh token is required' : 'Refresh token must be a string' })
    .trim()
    .min(1, 'Refresh token is required'),
});

export const logoutSchema = z.object({
  refreshToken: z.string().trim().min(1).optional(),
  allDevices: z.boolean().optional().default(false),
});
