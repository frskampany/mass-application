// This entrypoint intentionally has no static imports. Remove unrelated API
// credentials before loading pg or any other worker dependency.
for (const name of Object.keys(process.env)) {
  if (
    /^PG/i.test(name) ||
    name === 'DATABASE_URL' ||
    name.startsWith('JWT_SECRET') ||
    name.startsWith('JWT_PRIVATE') ||
    name === 'JWT_PUBLIC_KEY_FILES' ||
    name === 'JWT_ACTIVE_KID' ||
    name === 'JWT_LEGACY_HS256_ENABLED'
  ) {
    delete process.env[name];
  }
}

let active;
try {
  const worker = await import('./reconciliation-worker.js');
  active = await worker.startReconciliationWorker();
} catch {
  console.error('[reconciliation-worker] Startup failed; required configuration or dependencies are unavailable');
  process.exitCode = 1;
}

if (active) {
  let stopping = false;
  const stop = async (signal) => {
    if (stopping) return;
    stopping = true;
    console.log(`[reconciliation-worker] Received ${signal}; shutting down`);
    try {
      await active.shutdown();
    } catch {
      console.error('[reconciliation-worker] Shutdown failed');
      process.exitCode = 1;
    }
  };
  process.once('SIGINT', () => { void stop('SIGINT'); });
  process.once('SIGTERM', () => { void stop('SIGTERM'); });
}
