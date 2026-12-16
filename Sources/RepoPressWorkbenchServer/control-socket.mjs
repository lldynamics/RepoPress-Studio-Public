import { chmodSync, lstatSync, mkdirSync, unlinkSync } from 'node:fs';
import { createConnection, createServer } from 'node:net';
import { dirname } from 'node:path';

const MAX_COMMAND_BYTES = 16 * 1024;

function checkStaleSocket(socketPath) {
  let info;
  try {
    info = lstatSync(socketPath);
  } catch (error) {
    if (error.code === 'ENOENT') return Promise.resolve();
    throw error;
  }
  if (!info.isSocket()) {
    throw new Error(`Refusing to overwrite non-socket path: ${socketPath}`);
  }
  return new Promise((resolve, reject) => {
    const probe = createConnection(socketPath);
    probe.once('connect', () => {
      probe.destroy();
      reject(new Error(`Another workbench server is already listening on ${socketPath}`));
    });
    probe.once('error', () => {
      probe.destroy();
      try { unlinkSync(socketPath); } catch {}
      resolve();
    });
  });
}

export async function startControlSocket(socketPath, handlers) {
  mkdirSync(dirname(socketPath), { recursive: true, mode: 0o700 });
  await checkStaleSocket(socketPath);

  const server = createServer(socket => {
    socket.setTimeout(5000, () => socket.destroy());
    let buffer = '';
    socket.setEncoding('utf8');
    socket.on('data', chunk => {
      buffer += chunk;
      if (Buffer.byteLength(buffer) > MAX_COMMAND_BYTES) {
        socket.end(`${JSON.stringify({ ok: false, error: 'Command too large.' })}\n`);
        return;
      }
      const newline = buffer.indexOf('\n');
      if (newline < 0) return;
      const line = buffer.slice(0, newline).trim();
      buffer = '';
      void (async () => {
        try {
          const message = JSON.parse(line);
          if (!message || typeof message !== 'object' || typeof message.cmd !== 'string') {
            throw new Error('Invalid control command.');
          }
          const fn = Object.hasOwn(handlers, message.cmd) ? handlers[message.cmd] : null;
          if (typeof fn !== 'function') {
            throw new Error(`Unknown control command: ${message.cmd}`);
          }
          const result = await fn(message);
          socket.end(`${JSON.stringify({ ok: true, ...result })}\n`);
        } catch (error) {
          socket.end(`${JSON.stringify({ ok: false, error: error.message || 'Control command failed.' })}\n`);
        }
      })();
    });
  });

  await new Promise((resolve, reject) => {
    server.once('error', reject);
    let previousUmask = null;
    try {
      previousUmask = process.umask(0o177);
    } catch {}
    try {
      server.listen(socketPath, () => {
        try { chmodSync(socketPath, 0o600); } catch {}
        resolve();
      });
    } finally {
      if (previousUmask !== null) {
        try { process.umask(previousUmask); } catch {}
      }
    }
  });

  return {
    socketPath,
    close() {
      return new Promise(resolve => {
        server.close(() => {
          try { unlinkSync(socketPath); } catch {}
          resolve();
        });
      });
    }
  };
}

export function sendControlCommand(socketPath, payload, timeoutMs = 5000) {
  return new Promise((resolve, reject) => {
    const socket = createConnection(socketPath);
    let data = '';
    let settled = false;
    const finish = (err, val) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      socket.destroy();
      if (err) reject(err);
      else resolve(val);
    };
    const timer = setTimeout(() => finish(new Error('Timed out connecting to workbench control socket.')), timeoutMs);
    socket.setEncoding('utf8');
    socket.on('connect', () => {
      socket.write(`${JSON.stringify(payload)}\n`);
    });
    socket.on('data', chunk => {
      data += chunk;
      const newline = data.indexOf('\n');
      if (newline >= 0) {
        try {
          const parsed = JSON.parse(data.slice(0, newline));
          if (!parsed.ok) finish(new Error(parsed.error || 'Control command failed.'));
          else finish(null, parsed);
        } catch {
          finish(new Error('Invalid response from workbench control socket.'));
        }
      }
    });
    socket.on('error', error => finish(new Error(`Unable to reach workbench server at ${socketPath}: ${error.message}`)));
    socket.on('end', () => {
      if (!settled) finish(new Error('Control socket closed without a response.'));
    });
  });
}
