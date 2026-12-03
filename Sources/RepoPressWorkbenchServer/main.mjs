import { createInterface } from 'node:readline';
import { parseArgs } from 'node:util';
import { MarkdownStore } from './markdown-store.mjs';
import { createWorkbenchServer } from './server.mjs';

const usage = `Usage: node Sources/RepoPressWorkbenchServer/main.mjs --content DIRECTORY [--site-name NAME] [--port PORT] [--origin HTTPS_ORIGIN]

Runs the standalone Markdown workbench on IPv4 loopback. Use an SSH tunnel
or a trusted private HTTPS reverse proxy. Enter "pair" in the foreground
terminal to generate a fresh one-time pairing link.
`;

async function main() {
  const { values } = parseArgs({ options: {
    content: { type: 'string' },
    'site-name': { type: 'string' },
    port: { type: 'string', default: '18461' },
    origin: { type: 'string' },
    help: { type: 'boolean', short: 'h' }
  } });
  if (values.help) { process.stdout.write(usage); return; }
  if (!values.content || !/^[0-9]{1,5}$/u.test(values.port) ||
      Number(values.port) > 65535 || values['site-name']?.length > 120) {
    throw new Error('Specify an existing content directory, a valid port and a site name up to 120 characters.');
  }
  const store = new MarkdownStore(values.content, values['site-name']);
  const workbench = createWorkbenchServer({ store, origin: values.origin });
  await new Promise((resolve, reject) => {
    workbench.server.once('error', reject);
    workbench.listen(Number(values.port)).once('listening', resolve);
  });
  const pair = () => {
    try { console.log(`Pair within two minutes: ${workbench.issuePairingLink()}`); }
    catch (error) { console.error(error.message); }
  };
  pair();
  const input = process.stdin.isTTY ? createInterface({ input: process.stdin }) : null;
  input?.on('line', line => { if (line.trim() === 'pair') pair(); });
  const stop = async () => {
    input?.close();
    await workbench.close();
  };
  for (const signal of ['SIGINT', 'SIGTERM']) process.once(signal, () => {
    void stop().catch(error => { console.error(error.message); process.exitCode = 1; });
  });
}

main().catch(error => {
  console.error(error.message);
  process.exitCode = 1;
});
