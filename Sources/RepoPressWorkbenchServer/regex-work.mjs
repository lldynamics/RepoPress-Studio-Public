import { Worker } from 'node:worker_threads';
import { WorkbenchError } from './errors.mjs';

let active = 0;

// One sequential worker per request. Plain-text replacements never allocate one.
export async function withRegexWorker(operation, timeoutMs = 1000) {
  let worker;
  let deadline;
  const run = async input => {
    if (!worker) {
      if (active >= 4) throw new WorkbenchError(503, 'Matching is busy. Try again later.');
      worker = new Worker(new URL('./regex-worker.mjs', import.meta.url), {
        resourceLimits: { maxOldGenerationSizeMb: 96, maxYoungGenerationSizeMb: 16 }
      });
      active++;
      deadline = performance.now() + 15000;
    }
    return new Promise((resolve, reject) => {
      const fail = () => reject(new WorkbenchError(422, 'Matching stopped before completion.'));
      const reply = result => result.error
        ? reject(new WorkbenchError(result.status, result.error)) : resolve(result.value);
      const timer = setTimeout(() => reject(new WorkbenchError(408, 'Matching timed out.')),
        Math.min(timeoutMs, deadline - performance.now()));
      const cleanup = () => {
        clearTimeout(timer);
        worker.off('exit', cleanup).off('message', cleanup);
        worker.off('message', reply).off('exit', fail).off('error', fail);
      };
      worker.once('message', reply).once('exit', fail).once('error', fail);
      try { worker.postMessage(input); } catch (error) { cleanup(); reject(error); }
      worker.once('message', cleanup).once('exit', cleanup);
    });
  };
  try {
    return await operation(run);
  } finally {
    if (worker) {
      try { await worker.terminate(); } finally { active--; }
    }
  }
}
