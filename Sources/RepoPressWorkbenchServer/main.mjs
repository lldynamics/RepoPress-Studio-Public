import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { parseArgs } from 'node:util';
import { buildLegacyContentConfig, buildRepoConfig, loadConfigFile } from './config.mjs';
import { sendControlCommand } from './control-socket.mjs';
import { openWorkbenchDatabase } from './database.mjs';
import { LibraryStore } from './library-store.mjs';
import { MarkdownStore } from './markdown-store.mjs';
import { renderTerminalQR } from './qr-code.mjs';
import { createWorkbenchServer } from './server.mjs';

const usage = `Usage:
  node Sources/RepoPressWorkbenchServer/main.mjs [serve] --config FILE [options]
  node Sources/RepoPressWorkbenchServer/main.mjs [serve] --repo DIRECTORY --data-dir DIR [options]
  node Sources/RepoPressWorkbenchServer/main.mjs --content DIRECTORY [--site-name NAME] [--port PORT] [--origin HTTPS_ORIGIN]

Management subcommands (for a running headless daemon):
  node Sources/RepoPressWorkbenchServer/main.mjs pair [--socket PATH | --config FILE | --data-dir DIR] [--local] [--no-qr]
  node Sources/RepoPressWorkbenchServer/main.mjs devices [--socket PATH | --config FILE | --data-dir DIR] [--json]
  node Sources/RepoPressWorkbenchServer/main.mjs revoke <SHORT_ID|--all> [--socket PATH | --config FILE | --data-dir DIR]
  node Sources/RepoPressWorkbenchServer/main.mjs status [--socket PATH | --config FILE | --data-dir DIR] [--json]
  node Sources/RepoPressWorkbenchServer/main.mjs notes-export (--config FILE | --data-dir DIR) --out DIRECTORY [--json]
  node Sources/RepoPressWorkbenchServer/main.mjs notes-import (--config FILE | --data-dir DIR) --in DIRECTORY [--json]

Serve options:
  --config FILE              JSON configuration file declaring sites, dataDir, listen, and capabilities
  --repo DIRECTORY           Quick-start full mode for a single site repository (auto-detects SSG)
  --content DIRECTORY        Legacy lightweight single-directory Markdown mode (source-only)
  --content-dir REL          Override content directory relative to --repo
  --site-name NAME           Override site display name (up to 120 characters)
  --data-dir DIR             Persistent SQLite / snapshots / trash directory
  --socket PATH              Unix domain socket path for headless CLI control (0600)
  --host HOST                Listen host (default: 127.0.0.1; use 0.0.0.0 behind Docker reverse proxy with --origin)
  --port PORT                Listen port (default: 18461)
  --origin ORIGIN            External origin (HTTPS for reverse proxy/direct TLS, or HTTP with --allow-plain-lan-http)
  --tls-cert FILE            TLS certificate PEM for built-in direct HTTPS
  --tls-key FILE             TLS private key PEM for built-in direct HTTPS
  --allow-plain-lan-http     Explicitly allow cleartext LAN HTTP (14-day remembered grants, high-risk actions disabled)
  --allow-git-push           Enable single-article git push in --repo quick-start mode
  --allow-publish-all        Enable publish-all in --repo quick-start mode
  --no-initial-pair          Skip printing an initial pairing link on startup
  --no-qr                    Skip printing a terminal QR code with the pairing link
  -h, --help                 Show this help message
`;

function resolveSocketPath(values) {
  if (values.socket) return resolve(values.socket);
  if (values.config) {
    const cfg = loadConfigFile(values.config);
    if (cfg.controlSocket) return cfg.controlSocket;
  }
  if (values['data-dir']) return join(resolve(values['data-dir']), 'workbench.sock');
  throw new Error('Specify --socket, --config, or --data-dir to locate the running workbench daemon.');
}

async function runControlSubcommand(subcommand, argv) {
  const { values, positionals } = parseArgs({
    args: argv,
    allowPositionals: true,
    options: {
      socket: { type: 'string' },
      config: { type: 'string' },
      'data-dir': { type: 'string' },
      local: { type: 'boolean', default: false },
      all: { type: 'boolean', default: false },
      json: { type: 'boolean', default: false },
      'no-qr': { type: 'boolean', default: false },
      help: { type: 'boolean', short: 'h' }
    }
  });
  if (values.help) { process.stdout.write(usage); return; }
  const socketPath = resolveSocketPath(values);

  if (subcommand === 'pair') {
    const res = await sendControlCommand(socketPath, { cmd: 'pair', local: values.local });
    if (values.json) console.log(JSON.stringify(res, null, 2));
    else {
      console.log(`Pair within two minutes: ${res.link}`);
      if (!values['no-qr']) {
        const qr = renderTerminalQR(res.link);
        if (qr) {
          console.log('');
          console.log(qr);
          console.log('Scan with phone camera, or paste the link/code into RepoPress.');
        }
      }
    }
    return;
  }
  if (subcommand === 'devices') {
    const res = await sendControlCommand(socketPath, { cmd: 'devices' });
    if (values.json) {
      console.log(JSON.stringify(res.devices, null, 2));
      return;
    }
    if (!res.devices.length) {
      console.log('No active sessions or remembered devices.');
      return;
    }
    for (const dev of res.devices) {
      const flags = [
        dev.online ? 'online' : 'offline',
        dev.remembered ? 'remembered' : 'session',
        dev.plainHTTP ? 'plain-http' : 'secure'
      ].join(',');
      console.log(`${dev.id}\t${dev.name || '(unnamed)'}\t${flags}\t${dev.origin}\texpires=${dev.expiresAt}`);
    }
    return;
  }
  if (subcommand === 'revoke') {
    const id = positionals[0];
    if (!values.all && !id) {
      throw new Error('Specify a device short ID or --all.');
    }
    const res = await sendControlCommand(socketPath, { cmd: 'revoke', id, all: values.all });
    if (values.json) console.log(JSON.stringify(res, null, 2));
    else console.log(`Revoked ${res.revoked} session/device grant(s).`);
    return;
  }
  if (subcommand === 'status') {
    const res = await sendControlCommand(socketPath, { cmd: 'status' });
    if (values.json) console.log(JSON.stringify(res, null, 2));
    else {
      console.log(`PID ${res.pid} · mode=${res.mode} · site=${res.activeSiteName} (${res.activeSiteID}) · origins=${res.origins.join(', ')}`);
      if (res.edition === 'nas') {
        for (const [name, volume] of Object.entries(res.storage)) {
          console.log(`NAS ${name}: ${volume.path} · ${(volume.availableBytes / 1024 ** 3).toFixed(1)} GiB available`);
        }
      }
    }
  }
}

async function runServe(argv) {
  const { values } = parseArgs({
    args: argv,
    options: {
      config: { type: 'string' },
      repo: { type: 'string' },
      content: { type: 'string' },
      'content-dir': { type: 'string' },
      'site-name': { type: 'string' },
      'data-dir': { type: 'string' },
      socket: { type: 'string' },
      host: { type: 'string' },
      port: { type: 'string' },
      origin: { type: 'string' },
      'tls-cert': { type: 'string' },
      'tls-key': { type: 'string' },
      'allow-plain-lan-http': { type: 'boolean' },
      'allow-git-push': { type: 'boolean', default: false },
      'allow-publish-all': { type: 'boolean', default: false },
      'no-initial-pair': { type: 'boolean', default: false },
      'no-qr': { type: 'boolean', default: false },
      help: { type: 'boolean', short: 'h' }
    }
  });
  if (values.help) { process.stdout.write(usage); return; }

  const rawPort = values.port;
  if (rawPort !== undefined && (!/^[0-9]{1,5}$/u.test(rawPort) || Number(rawPort) > 65535)) {
    throw new Error('Specify a valid TCP port between 0 and 65535.');
  }
  if (values['site-name']?.length > 120) {
    throw new Error('Site name must be at most 120 characters.');
  }

  const tlsOverride = values['tls-cert'] || values['tls-key']
    ? { certPath: values['tls-cert'] || '', keyPath: values['tls-key'] || '' }
    : undefined;

  let workbench;
  let listenPort;
  let listenHost;
  let controlSocketPath = null;

  if (values.config) {
    const cfg = loadConfigFile(values.config, {
      ...(values['data-dir'] ? { dataDir: values['data-dir'] } : {}),
      ...(values.socket ? { controlSocket: values.socket } : {}),
      ...(values.host ? { host: values.host } : {}),
      ...(rawPort !== undefined ? { port: Number(rawPort) } : {}),
      ...(values.origin ? { origin: values.origin } : {}),
      ...(tlsOverride ? { tls: tlsOverride } : {}),
      ...(values['allow-plain-lan-http'] !== undefined ? { allowPlainLanHttp: values['allow-plain-lan-http'] } : {})
    });
    workbench = createWorkbenchServer({ config: cfg });
    listenPort = cfg.listen.port;
    listenHost = cfg.listen.host;
    controlSocketPath = cfg.controlSocket;
  } else if (values.repo) {
    const cfg = buildRepoConfig({
      repoPath: values.repo,
      siteName: values['site-name'],
      contentDir: values['content-dir'],
      dataDir: values['data-dir'],
      controlSocket: values.socket,
      host: values.host || '127.0.0.1',
      port: rawPort !== undefined ? Number(rawPort) : 18461,
      origin: values.origin,
      tls: tlsOverride,
      allowPlainLanHttp: Boolean(values['allow-plain-lan-http']),
      allowGitPush: values['allow-git-push'],
      allowPublishAll: values['allow-publish-all']
    });
    workbench = createWorkbenchServer({ config: cfg });
    listenPort = cfg.listen.port;
    listenHost = cfg.listen.host;
    controlSocketPath = cfg.controlSocket;
  } else if (values.content) {
    const cfg = buildLegacyContentConfig({
      contentPath: values.content,
      siteName: values['site-name'],
      port: rawPort !== undefined ? Number(rawPort) : 18461,
      origin: values.origin
    });
    const store = new MarkdownStore(values.content, values['site-name']);
    workbench = createWorkbenchServer({ store, origin: cfg.listen.origin });
    listenPort = cfg.listen.port;
    listenHost = cfg.listen.host;
  } else {
    throw new Error('Specify --config FILE, --repo DIRECTORY, or --content DIRECTORY.');
  }

  await new Promise((resolveReady, rejectReady) => {
    workbench.server.once('error', rejectReady);
    workbench.listen(listenPort, listenHost).once('listening', resolveReady);
  });

  if (controlSocketPath) {
    await workbench.startControl(controlSocketPath);
  }

  const pair = () => {
    try {
      const link = workbench.issuePairingLink();
      console.log(`Pair within two minutes: ${link}`);
      if (!values['no-qr'] && process.stdout.isTTY) {
        const qr = renderTerminalQR(link);
        if (qr) {
          console.log('');
          console.log(qr);
          console.log('Scan with phone camera, or paste the link/code into RepoPress.');
        }
      }
    } catch (error) { console.error(error.message); }
  };
  if (!values['no-initial-pair']) pair();

  const input = process.stdin.isTTY ? createInterface({ input: process.stdin }) : null;
  input?.on('line', line => {
    const cmd = line.trim();
    if (cmd === 'pair') pair();
  });

  const stop = async () => {
    input?.close();
    await workbench.close();
  };
  for (const signal of ['SIGINT', 'SIGTERM']) {
    process.once(signal, () => {
      void stop().catch(error => { console.error(error.message); process.exitCode = 1; });
    });
  }
}

function resolveDataDir(values) {
  if (values['data-dir']) return resolve(values['data-dir']);
  if (values.config) {
    const cfg = loadConfigFile(values.config);
    if (cfg.dataDir) return cfg.dataDir;
  }
  throw new Error('Specify --data-dir or --config to locate the workbench database.');
}

function runNotesInterchange(subcommand, argv) {
  const { values } = parseArgs({
    args: argv,
    options: {
      config: { type: 'string' },
      'data-dir': { type: 'string' },
      out: { type: 'string' },
      in: { type: 'string' },
      json: { type: 'boolean', default: false },
      help: { type: 'boolean', short: 'h' }
    }
  });
  if (values.help) { process.stdout.write(usage); return; }
  const dataDir = resolveDataDir(values);
  const db = openWorkbenchDatabase(dataDir);
  try {
    const library = new LibraryStore({ database: db });
    if (subcommand === 'notes-export') {
      if (!values.out) throw new Error('Specify --out DIRECTORY for notes-export.');
      const res = library.exportRPNotesPackage(values.out);
      if (values.json) console.log(JSON.stringify(res, null, 2));
      else console.log(`Exported ${res.count} note(s) to ${res.path}`);
      return;
    }
    if (!values.in) throw new Error('Specify --in DIRECTORY for notes-import.');
    const res = library.importRPNotesPackage(values.in);
    if (values.json) console.log(JSON.stringify(res, null, 2));
    else console.log(`Imported .rpnotes v1: inserted=${res.inserted}, skipped=${res.skipped}, conflictsKeptAsCopy=${res.conflictsKeptAsCopy}`);
  } finally {
    db.close();
  }
}

async function main() {
  const args = process.argv.slice(2);
  const first = args[0];
  if (first === '-h' || first === '--help') {
    process.stdout.write(usage);
    return;
  }
  if (['pair', 'devices', 'revoke', 'status'].includes(first)) {
    await runControlSubcommand(first, args.slice(1));
    return;
  }
  if (first === 'notes-export' || first === 'notes-import') {
    runNotesInterchange(first, args.slice(1));
    return;
  }
  await runServe(first === 'serve' ? args.slice(1) : args);
}

main().catch(error => {
  console.error(error.message);
  process.exitCode = 1;
});
