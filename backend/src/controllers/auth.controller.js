import { asyncHandler } from '../utils/asyncHandler.js';
import {
  getUserProfile,
  loginUser,
  logoutSession,
  refreshSession,
  registerUser,
} from '../services/auth.service.js';
import {
  loginSchema,
  logoutSchema,
  refreshSchema,
  registerSchema,
} from '../validators/auth.validator.js';

export function createAuthController(config, { db = null } = {}) {
  const register = asyncHandler(async (req, res) => {
    const input = registerSchema.parse(req.body);
    const result = await registerUser(
      {
        ...input,
        userAgent: req.get('user-agent'),
      },
      config,
      db
    );

    res.status(201).json({
      success: true,
      ...result,
    });
  });

  const login = asyncHandler(async (req, res) => {
    const input = loginSchema.parse(req.body);
    const result = await loginUser(
      {
        ...input,
        userAgent: req.get('user-agent'),
      },
      config,
      db
    );

    res.status(200).json({
      success: true,
      ...result,
    });
  });

  const me = asyncHandler(async (req, res) => {
    const user = await getUserProfile(req.auth.userId, db);
    res.status(200).json({
      success: true,
      user,
    });
  });

  const refresh = asyncHandler(async (req, res) => {
    const input = refreshSchema.parse(req.body);
    const result = await refreshSession(
      {
        ...input,
        userAgent: req.get('user-agent'),
      },
      config,
      db
    );

    res.status(200).json({
      success: true,
      ...result,
    });
  });

  const logout = asyncHandler(async (req, res) => {
    const input = logoutSchema.parse(req.body ?? {});
    await logoutSession(
      {
        refreshToken: input.refreshToken,
        allDevices: input.allDevices,
        userId: req.auth?.userId ?? null,
        sessionId: req.auth?.sessionId ?? null,
      },
      db
    );

    res.status(200).json({
      success: true,
      message: 'Session revoked successfully',
    });
  });

  return {
    register,
    login,
    me,
    refresh,
    logout,
  };
}
