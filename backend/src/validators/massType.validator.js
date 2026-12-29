import { z } from 'zod';

// Mass type name schema – non-empty, trimmed, max length 100, case‑insensitive unique enforced at DB level
export const massTypeSchema = z.object({
  name: z.string()
    .trim()
    .min(1, 'Mass type name cannot be empty')
    .max(100, 'Mass type name must be at most 100 characters'),
}).strict();

// Parameter schema for routes that use an ID (UUID)
export const massTypeIdParamSchema = z.object({
  id: z.string().uuid('Invalid mass type ID'),
});
