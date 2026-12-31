import { WorkbenchError } from './errors.mjs';

function rejectNulls(value) {
  if (value === null) throw new WorkbenchError(400, 'Workspace exchange package contains invalid null values.');
  if (Array.isArray(value)) {
    for (const item of value) rejectNulls(item);
  } else if (typeof value === 'object') {
    for (const child of Object.values(value)) rejectNulls(child);
  }
}

// The input has already passed JSON.parse. Track object scopes independently
// so escaped names and duplicate fields are checked before any digest fallback.
export function validatedExchangeJSON(bytes) {
  let raw;
  let pkg;
  try {
    raw = new TextDecoder('utf-8', { fatal: true }).decode(bytes);
    pkg = JSON.parse(raw);
  } catch {
    throw new WorkbenchError(400, 'The file is not valid UTF-8 JSON.');
  }
  const scopes = [];
  let payloadStart = -1;
  let payloadEnd = -1;
  let pendingPayload = false;
  for (let i = 0; i < raw.length; i += 1) {
    const token = raw[i];
    if (token === '"') {
      const start = i;
      for (i += 1; i < raw.length && raw[i] !== '"'; i += 1) {
        if (raw[i] === '\\') i += 1;
      }
      let after = i + 1;
      while (after < raw.length && /\s/u.test(raw[after])) after += 1;
      if (raw[after] !== ':') continue;
      const key = JSON.parse(raw.slice(start, i + 1));
      const fields = scopes.at(-1);
      if (fields.has(key)) throw new WorkbenchError(400, 'Duplicate workspace exchange field.');
      fields.add(key);
      pendingPayload = scopes.length === 1 && key === 'payload';
    } else if (token === '{' || token === '[') {
      if (scopes.length >= 64) throw new WorkbenchError(400, 'Workspace exchange nesting is too deep.');
      if (pendingPayload && scopes.length === 1 && token === '{') payloadStart = i;
      pendingPayload = false;
      scopes.push(token === '{' ? new Set() : null);
    } else if (token === '}' || token === ']') {
      if (scopes.length === 2 && payloadStart >= 0 && payloadEnd < 0) payloadEnd = i + 1;
      scopes.pop();
    }
  }
  rejectNulls(pkg);
  return { pkg, rawSlice: payloadStart >= 0 ? raw.slice(payloadStart, payloadEnd) : null };
}
