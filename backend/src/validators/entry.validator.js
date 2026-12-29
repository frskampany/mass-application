import { z } from 'zod';

const MONTH_NAMES = [
  'january',
  'february',
  'march',
  'april',
  'may',
  'june',
  'july',
  'august',
  'september',
  'october',
  'november',
  'december',
];

function parseMonth(val) {
  if (typeof val === 'number') return val;
  if (typeof val === 'string') {
    const trimmed = val.trim();
    if (/^\d{1,2}$/.test(trimmed)) {
      return Number(trimmed);
    }
    const idx = MONTH_NAMES.indexOf(trimmed.toLowerCase());
    if (idx !== -1) {
      return idx + 1;
    }
  }
  return val;
}

function isValidCalendarDate(dateStr) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(dateStr)) {
    return false;
  }
  const [y, m, d] = dateStr.split('-').map(Number);
  const dt = new Date(Date.UTC(y, m - 1, d));
  return (
    dt.getUTCFullYear() === y &&
    dt.getUTCMonth() === m - 1 &&
    dt.getUTCDate() === d
  );
}

const yearSchema = z.preprocess(
  (val) => (typeof val === 'string' && /^\d{4}$/.test(val.trim()) ? Number(val.trim()) : val),
  z
    .number({ invalid_type_error: 'Year must be a number' })
    .int('Year must be an integer')
    .min(1900, 'Year must be between 1900 and 2100')
    .max(2100, 'Year must be between 1900 and 2100')
);

const monthSchema = z.preprocess(
  parseMonth,
  z
    .number({ invalid_type_error: 'Month must be a valid month (1-12 or month name)' })
    .int('Month must be an integer')
    .min(1, 'Month must be between 1 and 12')
    .max(12, 'Month must be between 1 and 12')
);

const dateSchema = z
  .string({ required_error: 'Date is required' })
  .trim()
  .refine(isValidCalendarDate, { message: 'Date must be a valid YYYY-MM-DD calendar date' });

const optionalYearQuery = z.preprocess(
  (val) => (val === undefined || val === '' ? undefined : val),
  yearSchema.optional()
);

const optionalMonthQuery = z.preprocess(
  (val) => (val === undefined || val === '' ? undefined : val),
  monthSchema.optional()
);

const optionalDateQuery = z.preprocess(
  (val) => (val === undefined || val === '' ? undefined : val),
  dateSchema.optional()
);

export const entryIdParamSchema = z.object({
  id: z.string().uuid('Invalid entry ID'),
});

export const createEntrySchema = z.object({
  year: yearSchema,
  month: monthSchema,
  date: dateSchema,
  massTypeId: z.string().uuid('Invalid mass type ID').optional(),
  type: z.string().trim().max(100, 'Type must be at most 100 characters').nullable().optional(),
  offeredBy: z.string().trim().max(255, 'Offered by must be at most 255 characters').nullable().optional().default(null),
  remark: z.string().trim().max(1000, 'Remark must be at most 1000 characters').nullable().optional().default(null),
  amount: z.preprocess(
    (val) => (val === undefined || val === null || val === '' ? 0 : Number(val)),
    z
      .number({ invalid_type_error: 'Amount must be a number' })
      .finite('Amount must be finite')
      .min(0, 'Amount must be non-negative')
      .max(10_000_000, 'Amount must not exceed 10,000,000')
  ),
  celebrated: z.boolean().optional().default(false),
  celebratedOn: z
    .preprocess(
      (val) => (val === undefined || val === '' ? null : val),
      dateSchema.nullable()
    )
    .optional()
    .default(null),
}).superRefine((data, context) => {
  if (
    data.massTypeId === undefined &&
    (typeof data.type !== 'string' || data.type.trim().length === 0)
  ) {
    context.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['massTypeId'],
      message: 'A parish Mass Type ID or non-empty Mass Type name is required',
    });
  }
});

export const updateEntrySchema = z
  .object({
    year: yearSchema.optional(),
    month: monthSchema.optional(),
    date: dateSchema.optional(),
    massTypeId: z.string().uuid('Invalid mass type ID').optional(),
    type: z.string().trim().max(100, 'Type must be at most 100 characters').nullable().optional(),
    offeredBy: z.string().trim().max(255, 'Offered by must be at most 255 characters').nullable().optional(),
    remark: z.string().trim().max(1000, 'Remark must be at most 1000 characters').nullable().optional(),
    amount: z
      .preprocess(
        (val) => (typeof val === 'string' && val.trim() !== '' ? Number(val) : val),
        z
          .number({ invalid_type_error: 'Amount must be a number' })
          .finite('Amount must be finite')
          .min(0, 'Amount must be non-negative')
          .max(10_000_000, 'Amount must not exceed 10,000,000')
      )
      .optional(),
    celebrated: z.boolean().optional(),
    celebratedOn: z
      .preprocess(
        (val) => (val === '' ? null : val),
        dateSchema.nullable()
      )
      .optional(),
  })
  .refine((data) => Object.keys(data).length > 0, {
    message: 'At least one field must be provided for update',
  });

export const listEntriesQuerySchema = z
  .object({
    year: optionalYearQuery,
    month: optionalMonthQuery,
    type: z.preprocess(
      (val) => (typeof val === 'string' && val.trim() === '' ? undefined : val),
      z.string().trim().max(100).optional()
    ),
    search: z.preprocess(
      (val) => (typeof val === 'string' && val.trim() === '' ? undefined : val),
      z.string().trim().max(200).optional()
    ),
    dateFrom: optionalDateQuery,
    dateTo: optionalDateQuery,
    sortBy: z.preprocess(
      (val) => (val === undefined || val === '' ? 'date' : val),
      z.enum(['date', 'createdAt', 'amount'])
    ),
    sortOrder: z.preprocess(
      (val) => (val === undefined || val === '' ? 'desc' : String(val).toLowerCase()),
      z.enum(['asc', 'desc'])
    ),
    page: z.preprocess(
      (val) => (val === undefined || val === '' ? 1 : Number(val)),
      z.number().int().min(1, 'Page must be at least 1').max(10_000)
    ),
    limit: z.preprocess(
      (val) => (val === undefined || val === '' ? 20 : Number(val)),
      z.number().int().min(1, 'Limit must be between 1 and 100').max(100, 'Limit must be between 1 and 100')
    ),
  })
  .refine(
    (q) => !q.dateFrom || !q.dateTo || q.dateFrom <= q.dateTo,
    { message: 'dateFrom must be on or before dateTo', path: ['dateFrom'] }
  );

export const statsQuerySchema = z.object({
  year: optionalYearQuery,
  month: optionalMonthQuery,
});
