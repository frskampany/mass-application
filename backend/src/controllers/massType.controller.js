import { asyncHandler } from '../utils/asyncHandler.js';
import {
  listMassTypes,
  createMassType,
  updateMassType,
  deleteMassType,
} from '../services/massType.service.js';
import { massTypeSchema, massTypeIdParamSchema } from '../validators/massType.validator.js';

export function createMassTypeController({ db = null } = {}) {
  const list = asyncHandler(async (req, res) => {
    const types = await listMassTypes(req.auth.parishId, db);
    res.status(200).json({ success: true, massTypes: types });
  });

  const create = asyncHandler(async (req, res) => {
    const { name } = massTypeSchema.parse(req.body);
    const type = await createMassType(req.auth.parishId, { name }, db, req.auth);
    res.status(201).json({ success: true, massType: type });
  });

  const update = asyncHandler(async (req, res) => {
    const { id } = massTypeIdParamSchema.parse(req.params);
    const { name } = massTypeSchema.parse(req.body);
    const updated = await updateMassType(req.auth.parishId, id, { name }, db, req.auth);
    res.status(200).json({ success: true, massType: updated });
  });

  const remove = asyncHandler(async (req, res) => {
    const { id } = massTypeIdParamSchema.parse(req.params);
    await deleteMassType(req.auth.parishId, id, db, req.auth);
    res.status(200).json({ success: true, deletedId: id });
  });

  return { list, create, update, remove };
}
