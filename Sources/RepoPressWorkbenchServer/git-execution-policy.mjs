import { execFile } from 'node:child_process';
import { lstatSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { promisify } from 'node:util';
import { WorkbenchError } from './errors.mjs';

const execFileAsync = promisify(execFile);

const SAFE_GIT_ENV_KEYS = [
  'PATH', 'HOME', 'USER', 'LOGNAME', 'LANG', 'TMPDIR', 'TEMP', 'TMP',
  'SSH_AUTH_SOCK', 'SSH_AGENT_PID', 'GIT_SSH', 'GIT_SSH_COMMAND',
  'GIT_CONFIG_GLOBAL', 'GIT_CONFIG_NOSYSTEM', 'GIT_AUTHOR_NAME',
  'GIT_AUTHOR_EMAIL', 'GIT_COMMITTER_NAME', 'GIT_COMMITTER_EMAIL',
  'SSL_CERT_FILE', 'SSL_CERT_DIR', 'HTTP_PROXY', 'HTTPS_PROXY', 'NO_PROXY',
  'http_proxy', 'https_proxy', 'no_proxy'
];

function buildSafeGitEnv(repoRoot) {
  const env = {
    GIT_TERMINAL_PROMPT: '0',
    GIT_CEILING_DIRECTORIES: dirname(repoRoot),
    LC_ALL: 'C'
  };
  for (const key of SAFE_GIT_ENV_KEYS) {
    if (process.env[key] !== undefined) env[key] = process.env[key];
  }
  return env;
}

export function sanitizeGitErrorDetail(raw) {
  return String(raw || 'Git command failed.')
    .replace(/([a-zA-Z][a-zA-Z0-9+.-]*:\/\/)([^/\s]+)@/gu, '$1***@')
    .trim()
    .slice(0, 600);
}

// Ask Git itself for every key, including duplicates, without loading includes.
// Linked worktrees use their common local config. Separate worktree config,
// includes and named drivers cannot be neutralized with a single -c override.
const allowedNames = [
  /^core\.(?:repositoryformatversion|filemode|bare|logallrefupdates|ignorecase|precomposeunicode|autocrlf|eol|safecrlf|symlinks|protecthfs|protectntfs|bigfilethreshold|compression|packedgitlimit|untrackedcache|quotepath|hookspath|fsmonitor|sshcommand|pager|askpass|attributesfile)$/u,
  /^remote\.[^\0\n]+\.(?:url|pushurl|fetch|push|tagopt|prune|mirror)$/u,
  /^branch\.[^\0\n]+\.(?:remote|merge|pushremote|rebase|description|vscode-merge-base)$/u,
  /^(?:user\.(?:name|email|signingkey|useconfigonly)|extensions\.(?:objectformat|refstorage)|remote\.pushdefault|init\.defaultbranch|pull\.(?:ff|rebase)|push\.default|fetch\.prune|commit\.gpgsign|tag\.gpgsign|gpg\.program|log\.showsignature)$/u
];

export async function gitExecutionPolicy({ repoRoot, gitBin }, { localOnly, indexFile, timeout = 4000 } = {}) {
  const env = buildSafeGitEnv(repoRoot);
  env.GIT_ALLOW_PROTOCOL = 'file:https:ssh';
  env.GIT_PAGER = 'cat';
  env.GIT_EDITOR = '/usr/bin/false';
  env.GIT_SEQUENCE_EDITOR = '/usr/bin/false';
  if (localOnly) env.GIT_NO_LAZY_FETCH = '1';
  if (indexFile) env.GIT_INDEX_FILE = indexFile;
  const safetyArgs = [
    '-c', 'core.quotepath=false', '-c', 'core.fsmonitor=false', '-c', 'core.hooksPath=/dev/null',
    '-c', 'core.pager=cat', '-c', 'protocol.ext.allow=never', '-c', 'core.askPass=',
    '-c', 'core.attributesFile=/dev/null', '-c', 'gpg.program=/usr/bin/false',
    '-c', 'commit.gpgsign=false', '-c', 'tag.gpgsign=false', '-c', 'log.showSignature=false',
    '-c', 'submodule.recurse=false'
  ];
  if (env.GIT_SSH_COMMAND === undefined) safetyArgs.push('-c', 'core.sshCommand=ssh');
  if (localOnly) safetyArgs.push('-c', 'credential.helper=');
  try {
    const metadata = lstatSync(join(repoRoot, '.git'));
    if (!metadata.isDirectory() && !metadata.isFile()) throw new Error();
    const result = await execFileAsync(gitBin, [...safetyArgs, 'config', '--local', '--no-includes',
      '--null', '--name-only', '--list'], { cwd: repoRoot, env, timeout: Math.min(4000, timeout), maxBuffer: 256 * 1024 });
    const names = new Set(result.stdout.toLowerCase().split('\0').filter(Boolean));
    const blocked = [...names].some(name => !allowedNames.some(pattern => pattern.test(name)));
    return { names, blocked, safetyArgs, env };
  } catch {
    throw new WorkbenchError(409, 'Could not verify the local Git configuration.');
  }
}
