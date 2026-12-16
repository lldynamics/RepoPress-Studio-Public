import { createHash } from 'node:crypto';
import { WorkbenchError } from './errors.mjs';

const digest = value => createHash('sha256').update(value).digest('hex');

// The reviewed tree is constructed in a temporary index. The real index
// belongs to the user, including changes absent from the working directory.
export async function reviewedIndex(git, scope, mergeHeads, tree) {
  const paths = scope || ['.'];
  const staged = (await git.runGit(['--literal-pathspecs', 'diff', '--cached', '--raw',
    '--no-abbrev', '--no-renames', '-z', '--', ...paths])).stdout;
  if (staged) {
    if (!mergeHeads.length) {
      throw new WorkbenchError(409, '发布范围内有已暂存的改动，请先处理暂存区，再重新预览。');
    }
    // A resolved merge necessarily stages its resolutions. They may only
    // be installed if the exact staged blobs and modes appear in the review.
    const differing = new Set((await git.runGit(['diff', '--cached', '--name-only', '-z',
      '--no-renames', tree, '--'])).stdout.split('\0').filter(Boolean));
    if (staged.split('\0').some((entry, i) => i % 2 && differing.has(entry))) {
      throw new WorkbenchError(409, '合并结果与暂存区不一致，请重新检查。');
    }
  }
  return digest(staged);
}

export function recoverAbandonedReceipts(db, site) {
  db.prepare(`UPDATE publish_receipts SET phase=CASE WHEN commit_sha='' THEN 'unknown'
    ELSE 'verificationRequired' END, status='发布中断，请核对仓库', needs_attention=1, updated_at=?
    WHERE site_id=? AND phase='waiting'`).run(new Date().toISOString(), site);
}

// Read-only reconciliation. Neither a local HEAD nor a clean working directory
// proves delivery. Do not contact a destination that differs from the review.
export async function checkRemoteReceipts(git, receiptID) {
  const db = git.database.db;
  const rows = db.prepare(`SELECT id,commit_sha,branch,origin_digest FROM publish_receipts
    WHERE site_id=? AND phase='verificationRequired' AND commit_sha<>'' AND origin_digest IS NOT NULL
    AND (? IS NULL OR id=?) ORDER BY updated_at DESC`).all(git.siteConfig.id, receiptID, receiptID);
  if (!rows.length) return;
  const urls = (await git.runGit(['remote', 'get-url', '--push', '--all', 'origin'],
    { allowFailure: true, timeout: 5000 })).stdout.trimEnd().split('\n');
  if (urls.length !== 1 || !urls[0]) return;
  const heads = new Map();
  for (const row of rows) {
    if (digest(urls[0]) !== row.origin_digest) continue;
    if (!heads.has(row.branch)) {
      const ref = 'refs/heads/' + row.branch;
      const result = await git.runGit(['ls-remote', '--refs', '--', urls[0], ref],
        { allowFailure: true, timeout: 8000 });
      if (!result.ok) return;
      const [sha, name] = result.stdout.trim().split('\t');
      heads.set(row.branch, name === ref ? sha : '');
    }
    const tip = heads.get(row.branch);
    if (!tip || (tip !== row.commit_sha && !(await git.runGit(
      ['merge-base', '--is-ancestor', row.commit_sha, tip], { allowFailure: true, localOnly: true })).ok)) continue;
    db.prepare(`UPDATE publish_receipts SET phase='pushed',status='Git 推送已确认',needs_attention=0,
      error_message='',updated_at=? WHERE id=? AND site_id=? AND phase='verificationRequired' AND commit_sha=?`)
      .run(new Date().toISOString(), row.id, git.siteConfig.id, row.commit_sha);
  }
}
