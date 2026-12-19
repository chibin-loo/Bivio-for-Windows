// Opening a project while Bivio runs opens it in the running app (as a double-click on a .tex
// file does), and the second copy exits.
//   node MCP/tests/windows-single-instance.mjs <bivio.exe> <first project> <second project>
import net from 'node:net';
import os from 'node:os';
import { spawn } from 'node:child_process';
import assert from 'node:assert/strict';
import path from 'node:path';

const [exe, first, second] = process.argv.slice(2);
const pipe = process.platform === 'win32' ? `\\\\.\\pipe\\bivio-agent-${os.userInfo().username}` : process.env.BIVIO_AGENT_SOCKET;
const state = () => new Promise((resolve, reject) => {
  const s = net.createConnection({ path: pipe });
  let buf = '';
  s.on('connect', () => s.write(JSON.stringify({ id: '1', method: 'get_state', params: {}, expires_at: Date.now() / 1000 + 60 }) + '\n'));
  s.on('data', (d) => { buf += d; if (buf.includes('\n')) { s.end(); resolve(JSON.parse(buf).result); } });
  s.on('error', reject);
});
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
const same = (a, b) => path.resolve(a ?? '').toLowerCase() === path.resolve(b).toLowerCase();

const app = spawn(exe, [first], { detached: false, stdio: 'ignore' });
let s;
for (let i = 0; i < 60; i++) { try { s = await state(); if (s.project_path) break; } catch { /* starting */ } await wait(500); }
assert.ok(same(s?.project_path, first), `first project not open: ${s?.project_path}`);
const again = spawn(exe, [second], { stdio: 'ignore' });
const exited = await Promise.race([new Promise((r) => again.on('exit', () => r(true))), wait(20000).then(() => false)]);
assert.ok(exited, 'the second copy kept running');
for (let i = 0; i < 40; i++) { s = await state(); if (same(s.project_path, second)) break; await wait(500); }
assert.ok(same(s.project_path, second), `the running app didn't open the second project: ${s.project_path}`);
console.log('ok - a second launch opened its project in the running app and exited');
app.kill();
process.exit(0);
