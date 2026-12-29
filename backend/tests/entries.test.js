import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import { after, before, beforeEach, describe, it } from 'node:test';
import { createApp } from '../src/app.js';
import { createTestJwtConfig, signTestAccessToken } from './helpers/testJwtConfig.js';

function createInMemoryEntriesDb() {
  let entries = [];
  let users = [];
  let refreshTokens = [];
  const reconciliationSelectedEntryIds = new Set();
  let parishId = crypto.randomUUID();
  const massTypes = [
    { id: crypto.randomUUID(), parish_id: parishId, name: 'Thanksgiving' },
    { id: crypto.randomUUID(), parish_id: parishId, name: 'Requiem' },
  ];

  function applyFilters(rows, sql, params) {
    let result = [...rows];
    const userId = params[0];
    result = result.filter((r) => r.user_id === userId);
    if (params[1] === parishId) result = result.filter((r) => r.parish_id === parishId);

    const whereMatch = sql.match(/WHERE (.+?)(?: ORDER BY| GROUP BY|$)/i);
    if (!whereMatch) return result;
    const clauses = whereMatch[1].split(' AND ').map((s) => s.trim());

    for (const clause of clauses) {
      if (clause.startsWith('user_id = $')) continue;
      if (clause.startsWith('year = $')) {
        const idx = Number(clause.split('$')[1]) - 1;
        result = result.filter((r) => r.year === params[idx]);
      } else if (clause.startsWith('month = $')) {
        const idx = Number(clause.split('$')[1]) - 1;
        result = result.filter((r) => r.month === params[idx]);
      } else if (clause.startsWith('type = $')) {
        const idx = Number(clause.split('$')[1]) - 1;
        result = result.filter((r) => r.type === params[idx]);
      } else if (clause.includes('ILIKE $')) {
        const match = clause.match(/\$(\d+)/);
        const idx = Number(match[1]) - 1;
        const term = String(params[idx]).replace(/^%|%$/g, '').toLowerCase();
        result = result.filter(
          (r) =>
            (r.remark ?? '').toLowerCase().includes(term) ||
            (r.offered_by ?? '').toLowerCase().includes(term)
        );
      } else if (clause.startsWith('date >= $')) {
        const idx = Number(clause.split('$')[1]) - 1;
        result = result.filter((r) => r.date >= params[idx]);
      } else if (clause.startsWith('date <= $')) {
        const idx = Number(clause.split('$')[1]) - 1;
        result = result.filter((r) => r.date <= params[idx]);
      }
    }
    return result;
  }

  let database;
  database = {
    reset() {
      entries = [];
      reconciliationSelectedEntryIds.clear();
    },
    seedUsers(rows) {
      users = rows.map((row) => ({ ...row, parish_id: parishId }));
      refreshTokens = users.map((user) => ({
        id: crypto.randomUUID(), user_id: user.id,
        expires_at: new Date(Date.now() + 60 * 60 * 1000).toISOString(),
        revoked_at: null,
      }));
      return refreshTokens;
    },
    getParishId: () => parishId,
    getEntries: () => entries,
    getRefreshTokens: () => refreshTokens,
    getMassTypes: () => massTypes,
    selectEntryForReconciliation(id) { reconciliationSelectedEntryIds.add(id); },
    async query(sql, params = []) {
      const normalized = sql.replace(/\s+/g, ' ').trim().replace(/\bpublic\./g, '');

      if (normalized.startsWith('SELECT') && normalized.includes("to_regclass('parishes')")) {
        return { rows: [{ has_parishes: true, users_have_parish: true, entries_have_parish: true, has_invitations: true, has_mass_types: true, mass_types_have_parish: true, entries_have_mass_type_id: true, mass_types_have_is_default: true, has_entry_idempotency: true, has_parish_creation_idempotency: true }], rowCount: 1 };
      }

      if (normalized.startsWith('SELECT protected_lock_entry_actor(')) {
        const [userId, sessionId, requestedParishId] = params;
        const user = users.find((row) => row.id === userId && row.parish_id === requestedParishId);
        const session = refreshTokens.find((row) => row.id === sessionId && row.user_id === userId && !row.revoked_at && new Date(row.expires_at) > new Date());
        if (!user || !session) {
          const error = new Error('Active entry actor session not found');
          error.code = session ? '42501' : 'P0105';
          throw error;
        }
        return { rows: [{ protected_lock_entry_actor: user.role }], rowCount: 1 };
      }

      if (normalized.startsWith('SELECT protected_authorize_entry_write(')) {
        const [userId, sessionId, requestedParishId, entryId, operation, changesMassType] = params;
        const session = refreshTokens.find((row) => row.id === sessionId && row.user_id === userId && !row.revoked_at && new Date(row.expires_at) > new Date());
        if (!session) {
          const error = new Error('Active entry actor session not found');
          error.code = 'P0105';
          throw error;
        }
        const existing = entries.find((row) => row.id === entryId && row.user_id === userId && row.parish_id === requestedParishId);
        if (operation !== 'INSERT' && !existing) {
          const error = new Error('Entry not found');
          error.code = 'P0104';
          throw error;
        }
        if (reconciliationSelectedEntryIds.has(entryId) && (operation === 'DELETE' || (operation === 'UPDATE' && changesMassType))) {
          const error = new Error('Entry is selected for historical reconciliation');
          error.code = 'P0114';
          throw error;
        }
        // The PostgreSQL function returns VOID; callers use only success/error.
        return { rows: [{ protected_authorize_entry_write: null }], rowCount: 1 };
      }

      if (normalized.includes('FROM users u') && normalized.includes('WHERE u.id = $1')) {
        const user = users.find((row) => row.id === params[0]);
        const session = refreshTokens.find((row) => row.id === params[1] && row.user_id === params[0] && !row.revoked_at && new Date(row.expires_at) > new Date());
        return { rows: user ? [{ ...user, parish_name: 'Test Parish', parish_status: 'active', active_session_id: session?.id ?? null }] : [], rowCount: user ? 1 : 0 };
      }

      if (normalized.startsWith('SELECT id, name FROM mass_types') && normalized.includes('LOWER(name) = LOWER($2)')) {
        const massType = massTypes.find((row) => row.parish_id === params[0] && row.name.toLowerCase() === String(params[1]).toLowerCase());
        return { rows: massType ? [{ id: massType.id, name: massType.name }] : [], rowCount: massType ? 1 : 0 };
      }

      if (normalized.startsWith('SELECT id, name FROM mass_types WHERE id = $1')) {
        const massType = massTypes.find((row) => row.id === params[0] && row.parish_id === params[1]);
        return { rows: massType ? [{ id: massType.id, name: massType.name }] : [], rowCount: massType ? 1 : 0 };
      }

      if (normalized.startsWith('SELECT pg_catalog.pg_advisory_xact_lock_shared')) return { rows: [], rowCount: 1 };
      if (normalized.startsWith('SELECT pg_backend_pid()')) return { rows: [{ pid: 101 }], rowCount: 1 };

      if (normalized.startsWith('INSERT INTO entries')) {
        const [entryId, userId, entryParishId, massTypeId, year, month, date, type, offeredBy, remark, amount, celebrated, celebratedOn] = params;
        const now = new Date().toISOString();
        const row = {
          id: entryId,
          user_id: userId,
          parish_id: entryParishId,
          mass_type_id: massTypeId,
          year,
          month,
          date,
          type,
          offered_by: offeredBy,
          remark,
          amount: Number(amount).toFixed(2),
          celebrated: Boolean(celebrated),
          celebrated_on: celebratedOn,
          created_at: now,
          updated_at: now,
        };
        entries.push(row);
        return { rows: [{ ...row }], rowCount: 1 };
      }

      if (normalized.startsWith('SELECT COUNT(*)::int AS total FROM entries')) {
        const filtered = applyFilters(entries, normalized, params);
        return { rows: [{ total: filtered.length }], rowCount: 1 };
      }

      if (normalized.startsWith('SELECT') && normalized.includes('WHERE id = $1 AND user_id = $2')) {
        const [id, userId, requestedParishId] = params;
        const found = entries.find((e) => e.id === id && e.user_id === userId && e.parish_id === requestedParishId);
        if (normalized.startsWith('SELECT id, mass_type_id, type FROM entries')) {
          return { rows: found ? [{ id: found.id, mass_type_id: found.mass_type_id, type: found.type }] : [], rowCount: found ? 1 : 0 };
        }
        return { rows: found ? [{ ...found }] : [], rowCount: found ? 1 : 0 };
      }

      if (normalized.includes('FROM entries WHERE') && normalized.includes('LIMIT $')) {

        const filtered = applyFilters(entries, normalized, params);
        const limit = params[params.length - 2];
        const offset = params[params.length - 1];

        const orderMatch = normalized.match(/ORDER BY (\w+) (ASC|DESC)/i);
        const col = orderMatch ? orderMatch[1] : 'date';
        const dir = orderMatch && orderMatch[2].toUpperCase() === 'ASC' ? 1 : -1;

        filtered.sort((a, b) => {
          const av = col === 'amount' ? Number(a.amount) : a[col];
          const bv = col === 'amount' ? Number(b.amount) : b[col];
          if (av < bv) return -1 * dir;
          if (av > bv) return 1 * dir;
          return 0;
        });

        const pageRows = filtered.slice(offset, offset + limit).map((r) => ({ ...r }));
        return { rows: pageRows, rowCount: pageRows.length };
      }

      if (normalized.startsWith('UPDATE entries SET')) {
        const id = params[params.length - 3];
        const userId = params[params.length - 2];
        const requestedParishId = params[params.length - 1];
        const target = entries.find((e) => e.id === id && e.user_id === userId && e.parish_id === requestedParishId);
        if (!target) return { rows: [], rowCount: 0 };

        const setPart = normalized.match(/SET (.+?) WHERE/i)[1];
        const assignments = setPart.split(',').map((s) => s.trim());
        assignments.forEach((assign, idx) => {
          const field = assign.split('=')[0].trim();
          target[field] = field === 'amount' ? Number(params[idx]).toFixed(2) : params[idx];
        });
        target.updated_at = new Date().toISOString();
        return { rows: [{ ...target }], rowCount: 1 };
      }

      if (normalized.startsWith('DELETE FROM entries WHERE id = $1 AND user_id = $2')) {
        const [id, userId, requestedParishId] = params;
        const idx = entries.findIndex((e) => e.id === id && e.user_id === userId && e.parish_id === requestedParishId);
        if (idx === -1) return { rows: [], rowCount: 0 };
        const [removed] = entries.splice(idx, 1);
        return { rows: [{ id: removed.id }], rowCount: 1 };
      }

      if (normalized.includes('AS total_entries') && normalized.includes('GROUP BY year, month')) {
        const filtered = applyFilters(entries, normalized, params);
        const map = new Map();
        for (const r of filtered) {
          const key = `${r.year}-${r.month}`;
          if (!map.has(key)) {
            map.set(key, {
              year: r.year,
              month: r.month,
              total_entries: 0,
              total_amount: 0,
              total_celebrated: 0,
              total_pending: 0,
            });
          }
          const agg = map.get(key);
          agg.total_entries += 1;
          agg.total_amount += Number(r.amount);
          if (r.celebrated) agg.total_celebrated += 1;
          else agg.total_pending += 1;
        }
        const rows = [...map.values()].sort((a, b) => b.year - a.year || b.month - a.month);
        return { rows, rowCount: rows.length };
      }

      if (normalized.includes('AS total_entries') && normalized.includes('GROUP BY year')) {
        const filtered = applyFilters(entries, normalized, params);
        const map = new Map();
        for (const r of filtered) {
          if (!map.has(r.year)) {
            map.set(r.year, {
              year: r.year,
              total_entries: 0,
              total_amount: 0,
              total_celebrated: 0,
              total_pending: 0,
            });
          }
          const agg = map.get(r.year);
          agg.total_entries += 1;
          agg.total_amount += Number(r.amount);
          if (r.celebrated) agg.total_celebrated += 1;
          else agg.total_pending += 1;
        }
        const rows = [...map.values()].sort((a, b) => b.year - a.year);
        return { rows, rowCount: rows.length };
      }

      if (normalized.includes('AS total_entries') && !normalized.includes('GROUP BY')) {
        const filtered = applyFilters(entries, normalized, params);
        const total_entries = filtered.length;
        const total_amount = filtered.reduce((acc, r) => acc + Number(r.amount), 0);
        const total_celebrated = filtered.filter((r) => r.celebrated).length;
        const total_pending = filtered.filter((r) => !r.celebrated).length;
        return {
          rows: [{ total_entries, total_amount, total_celebrated, total_pending }],
          rowCount: 1,
        };
      }

      throw new Error(`Unhandled SQL in entries test double: ${normalized}`);
    },
    async connect() {
      let snapshot;
      return {
        async query(sql, params = []) {
          const command = sql.trim().toUpperCase();
          if (command === 'BEGIN') {
            snapshot = { entries: structuredClone(entries) };
            return { rows: [], rowCount: 0, command: 'BEGIN' };
          }
          if (command === 'COMMIT') {
            snapshot = undefined;
            return { rows: [], rowCount: 0, command: 'COMMIT' };
          }
          if (command === 'ROLLBACK') {
            if (snapshot) entries = snapshot.entries;
            snapshot = undefined;
            return { rows: [], rowCount: 0, command: 'ROLLBACK' };
          }
          return database.query(sql, params);
        },
        release() {},
      };
    },
  };
  return database;
}

describe('Phase 3 Mass Entries APIs', () => {
  const db = createInMemoryEntriesDb();
  const config = createTestJwtConfig({ nodeEnv: 'test', frontendUrls: [] });

  const userA = { id: crypto.randomUUID(), email: 'priest-a@parish.org', role: 'user', parish_id: db.getParishId() };
  const userB = { id: crypto.randomUUID(), email: 'priest-b@parish.org', role: 'user', parish_id: db.getParishId() };
  const seededSessions = db.seedUsers([userA, userB]);
  const tokenA = signTestAccessToken(userA, config, seededSessions[0].id);
  const tokenB = signTestAccessToken(userB, config, seededSessions[1].id);

  let server;
  let baseUrl;

  before(async () => {
    const app = createApp(config, { db });
    await new Promise((resolve) => {
      server = app.listen(0, '127.0.0.1', () => {
        baseUrl = `http://127.0.0.1:${server.address().port}`;
        resolve();
      });
    });
  });

  beforeEach(() => {
    db.reset();
  });

  after(async () => {
    if (server) {
      await new Promise((resolve) => server.close(resolve));
    }
  });

  async function createSampleEntry(token, overrides = {}) {
    const res = await fetch(`${baseUrl}/api/entries`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Authorization: `Bearer ${token}`,
      },
      body: JSON.stringify({
        year: 2026,
        month: 11,
        date: '2026-11-25',
        type: 'Thanksgiving',
        remark: 'Family intention',
        amount: 500,
        celebrated: false,
        ...overrides,
      }),
    });
    return { status: res.status, body: await res.json() };
  }

  it('rejects unauthorized requests on all entry endpoints with 401', async () => {
    const endpoints = [
      ['POST', '/api/entries'],
      ['GET', '/api/entries'],
      ['GET', '/api/entries/stats'],
      ['GET', `/api/entries/${crypto.randomUUID()}`],
      ['PUT', `/api/entries/${crypto.randomUUID()}`],
      ['DELETE', `/api/entries/${crypto.randomUUID()}`],
    ];

    for (const [method, path] of endpoints) {
      const res = await fetch(`${baseUrl}${path}`, { method });
      assert.equal(res.status, 401, `Expected 401 for ${method} ${path}`);
    }
  });

  it('rejects a token with a mismatched session ID even when the user has another active session', async () => {
    assert.ok(db.getRefreshTokens().some((row) => row.user_id === userA.id && !row.revoked_at));
    const tokenWithUnknownSession = signTestAccessToken(userA, config, crypto.randomUUID());

    const response = await fetch(`${baseUrl}/api/entries`, {
      headers: { Authorization: `Bearer ${tokenWithUnknownSession}` },
    });

    assert.equal(response.status, 401);
  });

  it('creates an entry, ignores client userId, and preserves all entry fields', async () => {
    const { status, body } = await createSampleEntry(tokenA, {
      userId: userB.id,
      user_id: userB.id,
      month: 'November',
      offeredBy: 'Thomas Family',
      celebrated: true,
      celebratedOn: '2026-11-26',
    });

    assert.equal(status, 201);
    assert.equal(body.success, true);
    assert.equal(body.entry.userId, userA.id);
    assert.equal(body.entry.year, 2026);
    assert.equal(body.entry.month, 11);
    assert.equal(body.entry.date, '2026-11-25');
    assert.equal(body.entry.type, 'Thanksgiving');
    assert.equal(body.entry.offeredBy, 'Thomas Family');
    assert.equal(body.entry.remark, 'Family intention');
    assert.equal(body.entry.amount, 500);
    assert.equal(body.entry.celebrated, true);
    assert.equal(body.entry.celebratedOn, '2026-11-26');
    assert.ok(body.entry.createdAt);
  });

  it('rejects invalid entry data with 400', async () => {
    const invalidRes = await createSampleEntry(tokenA, {
      year: 1800,
      month: 13,
      date: '2026-02-30',
      amount: -50,
    });

    assert.equal(invalidRes.status, 400);
    assert.equal(invalidRes.body.error.code, 'VALIDATION_ERROR');
  });

  it('lists, gets, updates, and deletes entries for the authenticated user', async () => {
    const created = await createSampleEntry(tokenA);
    const id = created.body.entry.id;

    // List
    const listRes = await fetch(`${baseUrl}/api/entries`, {
      headers: { Authorization: `Bearer ${tokenA}` },
    });
    const listBody = await listRes.json();
    assert.equal(listRes.status, 200);
    assert.equal(listBody.entries.length, 1);

    // Get by ID
    const getRes = await fetch(`${baseUrl}/api/entries/${id}`, {
      headers: { Authorization: `Bearer ${tokenA}` },
    });
    const getBody = await getRes.json();
    assert.equal(getRes.status, 200);
    assert.equal(getBody.entry.id, id);

    // Update
    const putRes = await fetch(`${baseUrl}/api/entries/${id}`, {
      method: 'PUT',
      headers: {
        'Content-Type': 'application/json',
        Authorization: `Bearer ${tokenA}`,
      },
      body: JSON.stringify({ celebrated: true, amount: 750 }),
    });
    const putBody = await putRes.json();
    assert.equal(putRes.status, 200);
    assert.equal(putBody.entry.celebrated, true);
    assert.equal(putBody.entry.amount, 750);

    // Delete
    const delRes = await fetch(`${baseUrl}/api/entries/${id}`, {
      method: 'DELETE',
      headers: { Authorization: `Bearer ${tokenA}` },
    });
    assert.equal(delRes.status, 200);

    const afterDel = await fetch(`${baseUrl}/api/entries/${id}`, {
      headers: { Authorization: `Bearer ${tokenA}` },
    });
    assert.equal(afterDel.status, 404);
  });

  it('allows an ordinary user to change an unselected entry to a parish Mass Type UUID', async () => {
    const created = await createSampleEntry(tokenA);
    const targetType = db.getMassTypes().find((row) => row.name === 'Requiem');

    const response = await fetch(`${baseUrl}/api/entries/${created.body.entry.id}`, {
      method: 'PUT',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${tokenA}` },
      body: JSON.stringify({ massTypeId: targetType.id }),
    });
    const body = await response.json();

    assert.equal(response.status, 200);
    assert.equal(body.entry.massTypeId, targetType.id);
    assert.equal(body.entry.type, 'Requiem');
  });

  it('rejects deleting an entry selected for reconciliation with HTTP 409', async () => {
    const created = await createSampleEntry(tokenA);
    const entryId = created.body.entry.id;
    db.selectEntryForReconciliation(entryId);

    const response = await fetch(`${baseUrl}/api/entries/${entryId}`, {
      method: 'DELETE',
      headers: { Authorization: `Bearer ${tokenA}` },
    });
    const body = await response.json();

    assert.equal(response.status, 409);
    assert.equal(body.error.code, 'ENTRY_RECONCILIATION_LOCKED');
    assert.ok(db.getEntries().some((row) => row.id === entryId));
  });

  it('rejects Mass Type changes to entries selected for reconciliation', async () => {
    const created = await createSampleEntry(tokenA);
    const entryId = created.body.entry.id;
    db.selectEntryForReconciliation(entryId);
    const targetType = db.getMassTypes().find((row) => row.name === 'Requiem');

    const response = await fetch(`${baseUrl}/api/entries/${entryId}`, {
      method: 'PUT',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${tokenA}` },
      body: JSON.stringify({ massTypeId: targetType.id }),
    });
    const body = await response.json();

    assert.equal(response.status, 409);
    assert.equal(body.error.code, 'ENTRY_RECONCILIATION_LOCKED');
    assert.equal(db.getEntries().find((row) => row.id === entryId).type, 'Thanksgiving');
  });

  it('prevents accessing, updating, or deleting another user entry', async () => {
    const createdA = await createSampleEntry(tokenA);
    const entryId = createdA.body.entry.id;

    const getB = await fetch(`${baseUrl}/api/entries/${entryId}`, {
      headers: { Authorization: `Bearer ${tokenB}` },
    });
    assert.equal(getB.status, 404);

    const putB = await fetch(`${baseUrl}/api/entries/${entryId}`, {
      method: 'PUT',
      headers: {
        'Content-Type': 'application/json',
        Authorization: `Bearer ${tokenB}`,
      },
      body: JSON.stringify({ celebrated: true }),
    });
    assert.equal(putB.status, 404);

    const delB = await fetch(`${baseUrl}/api/entries/${entryId}`, {
      method: 'DELETE',
      headers: { Authorization: `Bearer ${tokenB}` },
    });
    assert.equal(delB.status, 404);

    // Entry still belongs to A and is unchanged
    const getA = await fetch(`${baseUrl}/api/entries/${entryId}`, {
      headers: { Authorization: `Bearer ${tokenA}` },
    });
    assert.equal(getA.status, 200);
    assert.equal((await getA.json()).entry.celebrated, false);
  });

  it('supports year/month/type filtering, date range, remark search, sorting, and pagination', async () => {
    await createSampleEntry(tokenA, { year: 2025, month: 12, date: '2025-12-20', type: 'Requiem', remark: 'Soul of John', amount: 200 });
    await createSampleEntry(tokenA, { year: 2026, month: 11, date: '2026-11-10', type: 'Thanksgiving', remark: 'Anniversary blessing', amount: 300 });
    await createSampleEntry(tokenA, { year: 2026, month: 11, date: '2026-11-25', type: 'Thanksgiving', remark: 'Birthday blessing', amount: 500 });
    await createSampleEntry(tokenB, { year: 2026, month: 11, date: '2026-11-25', type: 'Thanksgiving', remark: 'User B blessing', amount: 999 });

    // Year + month + search
    const filteredRes = await fetch(
      `${baseUrl}/api/entries?year=2026&month=11&search=blessing&sortBy=date&sortOrder=asc`,
      { headers: { Authorization: `Bearer ${tokenA}` } }
    );
    const filteredBody = await filteredRes.json();
    assert.equal(filteredRes.status, 200);
    assert.equal(filteredBody.entries.length, 2);
    assert.equal(filteredBody.entries[0].date, '2026-11-10');
    assert.equal(filteredBody.entries[1].date, '2026-11-25');

    // Date range + pagination
    const pageRes = await fetch(
      `${baseUrl}/api/entries?dateFrom=2025-01-01&dateTo=2026-12-31&limit=2&page=2&sortBy=date&sortOrder=asc`,
      { headers: { Authorization: `Bearer ${tokenA}` } }
    );
    const pageBody = await pageRes.json();
    assert.equal(pageRes.status, 200);
    assert.equal(pageBody.pagination.total, 3);
    assert.equal(pageBody.pagination.totalPages, 2);
    assert.equal(pageBody.entries.length, 1);
    assert.equal(pageBody.entries[0].date, '2026-11-25');
  });

  it('returns accurate user-scoped dashboard statistics with optional year/month filters', async () => {
    await createSampleEntry(tokenA, { year: 2025, month: 12, date: '2025-12-20', amount: 200, celebrated: true });
    await createSampleEntry(tokenA, { year: 2026, month: 11, date: '2026-11-10', amount: 300, celebrated: false });
    await createSampleEntry(tokenA, { year: 2026, month: 11, date: '2026-11-25', amount: 500, celebrated: true });
    await createSampleEntry(tokenB, { year: 2026, month: 11, date: '2026-11-25', amount: 9000, celebrated: true });

    const allStatsRes = await fetch(`${baseUrl}/api/entries/stats`, {
      headers: { Authorization: `Bearer ${tokenA}` },
    });
    const allStats = (await allStatsRes.json()).stats;
    assert.equal(allStatsRes.status, 200);
    assert.equal(allStats.totalEntries, 3);
    assert.equal(allStats.totalAmount, 1000);
    assert.equal(allStats.totalCelebrated, 2);
    assert.equal(allStats.totalPending, 1);
    assert.equal(allStats.byYear.length, 2);
    assert.equal(allStats.byMonth.length, 2);

    const yearStatsRes = await fetch(`${baseUrl}/api/entries/stats?year=2026&month=11`, {
      headers: { Authorization: `Bearer ${tokenA}` },
    });
    const yearStats = (await yearStatsRes.json()).stats;
    assert.equal(yearStatsRes.status, 200);
    assert.equal(yearStats.totalEntries, 2);
    assert.equal(yearStats.totalAmount, 800);
    assert.equal(yearStats.totalCelebrated, 1);
    assert.equal(yearStats.totalPending, 1);
  });
});
