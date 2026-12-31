// Only the launcher holds the other ends of these pipes. Losing the window
// (including a crash) closes stdin and tears down this particular listener.
import { once } from 'node:events';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import { buildRepoConfig } from '../config.mjs';
import { createWorkbenchServer } from '../server.mjs';

async function run(repoPath, stateRoot) {
  process.umask(0o077);
  const config = buildRepoConfig({ repoPath, host: '127.0.0.1', port: 0, controlSocket: null });
  config.edition = 'desktop';
  config.dataDir = join(stateRoot, config.sites[0].id);
  const app = createWorkbenchServer({ config });
  try {
    // Preserve the browser's storage origin across restarts. Never attach to
    // another process if it has since occupied the old port.
    const saved = Number(app.database.getState('desktopPort'));
    const port = Number.isInteger(saved) && saved >= 1024 && saved <= 65535 ? saved : 0;
    try {
      await once(app.listen(port), 'listening');
    } catch (error) {
      if (!port || error.code !== 'EADDRINUSE') throw error;
      await once(app.listen(0), 'listening');
    }
    app.database.setState('desktopPort', String(app.server.address().port));

    const input = createInterface({ input: process.stdin, terminal: false });
    const stop = () => input.close();
    process.once('SIGTERM', stop);
    process.once('SIGINT', stop);
    process.stdout.on('error', stop);
    function open() {
      try {
        const link = app.issuePairingLink({ local: true });
        process.stdout.write(link + '\n');
      } catch {
        process.stdout.write('retry\n');
      }
    }
    open();
    for await (const line of input) {
      if (line === 'open') open();
    }
  } finally {
    await app.close();
  }
}

try {
  await run(...process.argv.slice(2));
} catch {
  // Never include the pairing URL, file paths or repository content in logs.
  process.exitCode = 1;
}
