import { asyncHandler } from '../utils/asyncHandler.js';
import { ApiError } from '../utils/apiError.js';
import {
  createFirstAdminInvitation,
  createMemberInvitation,
  createParish,
  listParishes,
  revokeInvitation,
  updateParish,
} from '../services/parish.service.js';
import {
  createParishSchema,
  invitationIdParamSchema,
  parishIdParamSchema,
  updateParishSchema,
} from '../validators/parish.validator.js';

export function createParishController({ db = null } = {}) {
  const list = asyncHandler(async (_req, res) => {
    res.status(200).json({ success: true, parishes: await listParishes(db) });
  });

  const create = asyncHandler(async (req, res) => {
    const { name } = createParishSchema.parse(req.body);
    const rawIdempotencyKey = req.get('Idempotency-Key');
    const idempotencyKey = rawIdempotencyKey?.trim();
    if (!/^[A-Za-z0-9._:-]{1,200}$/.test(idempotencyKey ?? '')) {
      throw new ApiError(400, 'A valid Idempotency-Key header is required', 'VALIDATION_ERROR');
    }
    const parish = await createParish(name, req.auth, idempotencyKey, db);
    res.status(201).json({ success: true, parish });
  });

  const update = asyncHandler(async (req, res) => {
    const { parishId } = parishIdParamSchema.parse(req.params);
    const updates = updateParishSchema.parse(req.body);
    const parish = await updateParish(parishId, updates, req.auth, db);
    res.status(200).json({ success: true, parish });
  });

  const firstAdminInvitation = asyncHandler(async (req, res) => {
    const { parishId } = parishIdParamSchema.parse(req.params);
    const invitation = await createFirstAdminInvitation(parishId, req.auth, db);
    res.status(201).json({ success: true, invitation });
  });

  const memberInvitation = asyncHandler(async (req, res) => {
    const invitation = await createMemberInvitation(req.auth, db);
    res.status(201).json({ success: true, invitation });
  });

  const revoke = asyncHandler(async (req, res) => {
    const { id } = invitationIdParamSchema.parse(req.params);
    const revoked = await revokeInvitation(id, req.auth, db);
    res.status(200).json({ success: true, revokedId: revoked.id });
  });

  return { list, create, update, firstAdminInvitation, memberInvitation, revoke };
}
