import { asyncHandler } from '../utils/asyncHandler.js';
import { ApiError } from '../utils/apiError.js';
import {
  createEntry,
  deleteEntry,
  getEntryById,
  getEntryStats,
  listEntries,
  updateEntry,
} from '../services/entry.service.js';
import {
  createEntrySchema,
  entryIdParamSchema,
  listEntriesQuerySchema,
  statsQuerySchema,
  updateEntrySchema,
} from '../validators/entry.validator.js';

export function createEntryController({ db = null } = {}) {
  const create = asyncHandler(async (req, res) => {
    const data = createEntrySchema.parse(req.body);
    const rawIdempotencyKey = req.get('Idempotency-Key');
    const idempotencyKey = rawIdempotencyKey?.trim();
    if (rawIdempotencyKey !== undefined && !/^[A-Za-z0-9._:-]{1,200}$/.test(idempotencyKey ?? '')) {
      throw new ApiError(400, 'Invalid Idempotency-Key header', 'VALIDATION_ERROR');
    }
    const entry = await createEntry(req.auth.userId, req.auth.parishId, data, db, idempotencyKey || null, req.auth.sessionId);

    res.status(201).json({
      success: true,
      entry,
    });
  });

  const list = asyncHandler(async (req, res) => {
    const filters = listEntriesQuerySchema.parse(req.query);
    const result = await listEntries(req.auth.userId, req.auth.parishId, filters, db);

    res.status(200).json({
      success: true,
      ...result,
    });
  });

  const stats = asyncHandler(async (req, res) => {
    const filters = statsQuerySchema.parse(req.query);
    const summary = await getEntryStats(req.auth.userId, req.auth.parishId, filters, db);

    res.status(200).json({
      success: true,
      stats: summary,
    });
  });

  const getById = asyncHandler(async (req, res) => {
    const { id } = entryIdParamSchema.parse(req.params);
    const entry = await getEntryById(req.auth.userId, req.auth.parishId, id, db);

    res.status(200).json({
      success: true,
      entry,
    });
  });

  const update = asyncHandler(async (req, res) => {
    const { id } = entryIdParamSchema.parse(req.params);
    const updates = updateEntrySchema.parse(req.body);
    const entry = await updateEntry(req.auth.userId, req.auth.parishId, id, updates, db, req.auth.sessionId);

    res.status(200).json({
      success: true,
      entry,
    });
  });

  const remove = asyncHandler(async (req, res) => {
    const { id } = entryIdParamSchema.parse(req.params);
    const deleted = await deleteEntry(req.auth.userId, req.auth.parishId, id, db, req.auth.sessionId);

    res.status(200).json({
      success: true,
      deletedId: deleted.id,
    });
  });

  return {
    create,
    list,
    stats,
    getById,
    update,
    remove,
  };
}
