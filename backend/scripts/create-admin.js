// Direct administrator creation is intentionally disabled. Parish admins must
// be created by redeeming a first-admin invitation issued by a platform
// operator, so the account receives its parish membership atomically.
console.error(
  '[admin:create] Direct admin creation is disabled. Use the platform-operator invitation workflow.'
);
process.exitCode = 1;
