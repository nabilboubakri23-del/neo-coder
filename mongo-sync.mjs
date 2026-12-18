// Snapshot/restore the agent state to MongoDB Atlas free tier (512 MB).
// Only used when MONGODB_URI is set. Two gzipped tarballs, not a filesystem.
import { MongoClient, GridFSBucket } from 'mongodb';
import { spawnSync } from 'node:child_process';
import { createReadStream, createWriteStream, existsSync, mkdirSync, rmSync } from 'node:fs';

const uri = process.env.MONGODB_URI;
const mode = process.argv[2];
if (!uri) {
  console.log('no MONGODB_URI, nothing to do');
  process.exit(0);
}

const CODEX_HOME = process.env.CODEX_HOME || '/home/coder/.codex';
const WORKSPACE = process.env.WORKSPACE || '/home/coder/work';

const files = [
  { name: 'codex-state.tar.gz', root: CODEX_HOME, skip: ['log', 'tmp'] },
  { name: 'workspace.tar.gz', root: WORKSPACE, skip: ['.git', 'node_modules'] },
];

const client = new MongoClient(uri, { serverSelectionTimeoutMS: 15000 });
await client.connect();
const bucket = new GridFSBucket(client.db('neo_coder'), { bucketName: 'snapshots' });

for (const f of files) {
  if (mode === 'backup') {
    if (!existsSync(f.root)) continue;
    const tmp = `/tmp/${f.name}`;
    rmSync(tmp, { force: true });
    const skip = f.skip.flatMap((s) => ['--exclude', `./${s}`]);
    spawnSync('tar', ['-czf', tmp, '-C', f.root, ...skip, '.']);
    if (!existsSync(tmp)) continue;
    const existing = await bucket.find({ filename: f.name }).toArray();
    for (const old of existing) await bucket.delete(old._id);
    await new Promise((res, rej) => {
      createReadStream(tmp).pipe(bucket.openUploadStream(f.name)).on('error', rej).on('finish', res);
    });
    console.log('backed up', f.name);
  }

  if (mode === 'restore') {
    const [doc] = await bucket.find({ filename: f.name }).sort({ uploadDate: -1 }).limit(1).toArray();
    if (!doc) continue;
    mkdirSync(f.root, { recursive: true });
    const tmp = `/tmp/${f.name}`;
    await new Promise((res, rej) => {
      bucket.openDownloadStream(doc._id).pipe(createWriteStream(tmp)).on('error', rej).on('finish', res);
    });
    spawnSync('tar', ['-xzf', tmp, '-C', f.root]);
    console.log('restored', f.name);
  }
}

await client.close();
