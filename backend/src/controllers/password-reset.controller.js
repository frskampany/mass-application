import { asyncHandler } from '../utils/asyncHandler.js';
import { requestPasswordReset, confirmPasswordReset } from '../services/password-reset.service.js';
import { passwordResetRequestSchema, passwordResetConfirmSchema } from '../validators/password-reset.validator.js';

export function createPasswordResetController({ db = null } = {}) {
  const request = asyncHandler(async (req, res) => {
    const input = passwordResetRequestSchema.parse(req.body);
    const result = await requestPasswordReset(input.email, db);
    res.status(200).json({ success: true, ...result });
  });

  const confirm = asyncHandler(async (req, res) => {
    const input = passwordResetConfirmSchema.parse(req.body);
    const result = await confirmPasswordReset(input, db);
    res.status(200).json({ success: true, ...result });
  });

  return { request, confirm };
}
