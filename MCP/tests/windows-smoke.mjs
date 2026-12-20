// Drives the running Windows (or Linux) app through the real MCP server, the way an assistant
// would: the core of MCP/tests/integration.mjs for the tools this port supports.
//   node MCP/tests/windows-smoke.mjs --project <folder the app has open> [--socket <pipe or socket>]
// Without --socket the server's default address is used, which checks it matches the app's.
import { Client } from '@modelcontextprotocol/sdk/client/index.js';
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js';
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import { execFileSync } from 'node:child_process';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const arg = (n) => { const i = process.argv.indexOf(n); return i >= 0 ? process.argv[i + 1] : undefined; };
const socket = arg('--socket'), project = arg('--project');
const here = path.dirname(fileURLToPath(import.meta.url));
const server = path.join(here, '../server.mjs');
const client = new Client({ name: 'bivio-windows-smoke', version: '1' });
await client.connect(new StdioClientTransport({ command: process.execPath, args: socket ? [server, '--socket', socket] : [server], stderr: 'inherit' }));
const passed = [];
const record = (what) => { passed.push(what); console.log('ok -', what); };
let session;
async function tool(name, args = {}, expectedError) {
  const withSession = ['get_state', 'open_project', 'create_project', 'import_pdf'].includes(name) ? args : { session_id: session, ...args };
  const result = await client.callTool({ name, arguments: withSession });
  const data = result.structuredContent ?? JSON.parse(result.content[0].text);
  if (expectedError) {
    assert.equal(result.isError, true, `${name} must fail with ${expectedError}: ${JSON.stringify(data)}`);
    assert.equal(data.error.code, expectedError, JSON.stringify(data));
    return data;
  }
  assert.ok(!result.isError, `${name}: ${JSON.stringify(data)}`);
  return data;
}

// The app may still be opening the project.
let state;
for (let i = 0; i < 120; i++) {
  try { state = await tool('get_state'); if (state.project_path && state.last_build) break; } catch { /* not listening yet */ }
  await new Promise((r) => setTimeout(r, 500));
}
assert.ok(state?.project_path, 'the app never reported an open project');
session = state.session_id;
assert.equal(path.resolve(state.project_path).toLowerCase(), path.resolve(project).toLowerCase());
assert.equal(state.main_document, 'report.tex');
record(`get_state: ${state.project_name}, engine ${state.engine}, engines ${state.engines.join(',')}`);

await tool('set_options', { auto: false });
const read = await tool('read_file', { path: 'report.tex' });
assert.equal(read.source, 'editor');
const before = '\\author{Sample Report}', after = '\\author{Agent Report}';
const start = read.text.indexOf(before);
assert.ok(start >= 0, 'author line missing');
await tool('apply_edit', { path: 'report.tex', expected_sha256: '0'.repeat(64), edits: [{ start_utf16: 0, length_utf16: 0, text: 'x' }] }, 'CONTENT_CONFLICT');
await tool('apply_edit', { path: 'report.tex', expected_sha256: read.sha256, edits: [{ start_utf16: 0, length_utf16: 3, text: 'x' }, { start_utf16: 1, length_utf16: 1, text: 'y' }] }, 'OVERLAPPING_EDITS');
await tool('apply_edit', { path: 'report.tex', expected_sha256: read.sha256, edits: [{ start_utf16: read.text.length + 1, length_utf16: 1, text: 'x' }] }, 'INVALID_RANGE');
const edited = await tool('apply_edit', { path: 'report.tex', expected_sha256: read.sha256, edits: [{ start_utf16: start, length_utf16: before.length, text: after }] });
assert.equal(edited.source, 'editor');
assert.ok((await tool('read_file', { path: 'report.tex' })).text.includes(after));
record('apply_edit changes the live editor and refuses stale, overlapping and out-of-range edits');

for (const bad of ['../outside.txt', '.bivio/project.json', path.join(path.dirname(project), 'elsewhere.txt')]) await tool('read_file', { path: bad }, 'OUTSIDE_PROJECT');
await tool('create_file', { path: '../escape.tex', text: 'x' }, 'OUTSIDE_PROJECT');
record('paths outside the project and project data are refused');

await tool('save_file');
assert.ok((await fs.readFile(path.join(project, 'report.tex'), 'utf8')).includes(after));
const built = await tool('compile');
assert.equal(built.success, true, JSON.stringify(built));
assert.equal((await tool('get_state')).pdf_current, true);
record(`save_file and compile (${built.seconds.toFixed(1)} s)`);
const pdfText = await tool('get_pdf_text', { page: 1 });
assert.ok(pdfText.text.includes('Agent Report'), pdfText.text.slice(0, 300));
record('get_pdf_text reads the new build');

const lines = (await tool('read_file', { path: 'report.tex' })).text.split('\n');
const heading = lines.findIndex((l) => l.includes('\\section{')) + 1;
const jump = await tool('jump_to_pdf', { path: 'report.tex', line: heading });
assert.equal(jump.page, 1);
const back = await tool('jump_to_source', { page: jump.page, x: jump.x + 5, y: jump.y + jump.height / 2 });
assert.equal(back.path, 'report.tex');
assert.ok(Math.abs(back.line - heading) <= 1, `jump_to_source gave line ${back.line}, expected ${heading}`);
record(`SyncTeX through the agent: line ${heading} -> page ${jump.page} -> line ${back.line}`);

await tool('create_file', { path: 'notes/agent.txt', text: 'From an agent.\n' });
const copy = await tool('duplicate_file', { path: 'notes/agent.txt' });
assert.equal(copy.path, 'notes/agent copy.txt');
const renamed = await tool('rename_file', { path: copy.path, new_name: 'renamed.txt' });
assert.equal(renamed.path, 'notes/renamed.txt');
const files = (await tool('list_files')).files.map((f) => f.path);
assert.ok(files.includes('notes/agent.txt') && files.includes('notes/renamed.txt') && !files.includes('notes/agent copy.txt'));
record('create_file, duplicate_file, rename_file, list_files');
await tool('create_file', { path: 'notes/run.bat', text: 'echo hi\r\n' });
await tool('open_external', { path: 'notes/run.bat' }, 'NOT_OPENABLE');
// Run by their language where it's installed, so opening one would run what an assistant wrote.
for (const ext of ['py', 'lua', 'html']) {
  await tool('create_file', { path: `notes/run.${ext}`, text: 'x' });
  await tool('open_external', { path: `notes/run.${ext}` }, 'NOT_OPENABLE');
}
const sel = await tool('read_file', { path: 'report.tex' });
const word = sel.text.indexOf('Numerical');
const bolded = await tool('execute_latex_command', { command: 'bold', expected_sha256: sel.sha256, start_utf16: word, length_utf16: 'Numerical'.length });
assert.ok((await tool('read_file', { path: 'report.tex' })).text.includes('\\textbf{Numerical}'));
await tool('execute_latex_command', { command: 'bold', expected_sha256: sel.sha256, start_utf16: 0, length_utf16: 0 }, 'CONTENT_CONFLICT');
const unbold = await tool('read_file', { path: 'report.tex' });
const at2 = unbold.text.indexOf('\\textbf{Numerical}');
await tool('apply_edit', { path: 'report.tex', expected_sha256: unbold.sha256, edits: [{ start_utf16: at2, length_utf16: '\\textbf{Numerical}'.length, text: 'Numerical' }] });
record('execute_latex_command (hash-checked), and open_external refuses programs and scripts');

const arrow = [[{ x: 10, y: 50 }, { x: 60, y: 50 }, { x: 110, y: 50 }], [{ x: 90, y: 35 }, { x: 110, y: 50 }, { x: 90, y: 65 }]];
const matches = (await tool('recognize_symbol', { strokes: arrow, limit: 10 })).matches;
assert.ok(matches.some((m) => m.command.includes('rightarrow')), JSON.stringify(matches.map((m) => m.command)));
assert.ok((await tool('search_symbols', { query: 'infty' })).symbols.some((s) => s.command === '\\infty'));
record('recognize_symbol and search_symbols');

const packages = await tool('search_packages', { query: 'booktabs', limit: 3 });
assert.ok(packages.packages.some((p) => p.name === 'booktabs'));
const booktabs = await tool('get_package', { name: 'booktabs' });
assert.ok(booktabs.imports.includes('\\usepackage{booktabs}') && booktabs.description.length > 0);
await tool('get_package', { name: 'bivio-nonexistent-package-fixture' }, 'NOT_FOUND');
// The sample loads it, so it ships in the package cache.
assert.ok(booktabs.installed_files.includes('booktabs.sty') && booktabs.uninstallable === false, JSON.stringify(booktabs.installed_files));
record('search_packages and get_package');

// A build names what is missing; assistants can't install it, only the user can.
await tool('create_file', { path: 'needs.tex', text: '\\documentclass{article}\n\\usepackage{fixdif}\n\\usepackage{enumitem}\n\\usepackage{bivionosuchpackage}\n\\begin{document}\nx\n\\end{document}\n' });
await tool('set_main_document', { path: 'needs.tex' });
const lacking = await tool('compile');
assert.equal(lacking.success, false);
assert.deepEqual(lacking.missing_packages.map((m) => [m.name, m.installable]), [['fixdif', true], ['enumitem', true], ['bivionosuchpackage', false]]);
await tool('set_main_document', { path: 'report.tex' });
assert.equal((await tool('compile')).success, true);
assert.ok(!(await client.listTools()).tools.some((t) => /install/i.test(t.name)), 'no tool may install packages');
record('compile lists missing packages, and no tool installs them');

const broken = await tool('read_file', { path: 'report.tex' });
const at = broken.text.indexOf('\\maketitle');
await tool('apply_edit', { path: 'report.tex', expected_sha256: broken.sha256, edits: [{ start_utf16: at, length_utf16: 0, text: '\\undefinedAgentCommand\n' }] });
const failed = await tool('compile');
assert.equal(failed.success, false);
assert.ok(failed.issues.some((i) => i.file.includes('report')), JSON.stringify(failed.issues));
assert.ok((await tool('get_build_log')).log.includes('undefinedAgentCommand'));
await tool('export_pdf', {}, 'BUILD_FAILED');
const fixed = await tool('read_file', { path: 'report.tex' });
await tool('apply_edit', { path: 'report.tex', expected_sha256: fixed.sha256, edits: [{ start_utf16: at, length_utf16: '\\undefinedAgentCommand\n'.length, text: '' }] });
const exported = await tool('export_pdf');
assert.equal(path.resolve(exported.path).toLowerCase(), path.resolve(project, 'report.pdf').toLowerCase());
const info = await tool('get_file_info', { path: 'report.pdf' });
assert.ok(info.bytes > 0 && info.pages === 4, JSON.stringify(info));
record('a failed build reports its issue and log; export_pdf refuses it, then builds and exports once fixed');

const settingsBefore = await tool('get_settings');
const changed = await tool('set_settings', { expected_settings_sha256: settingsBefore.settings_sha256, settings: { font_size: 21, color_scheme: 'Solarized Dark', line_spacing: 1.5 } });
assert.equal(changed.values.font_size, 21);
assert.equal(changed.values.color_scheme, 'Solarized Dark');
await tool('set_settings', { expected_settings_sha256: settingsBefore.settings_sha256, settings: { font_size: 20 } }, 'SETTINGS_CONFLICT');
await tool('set_settings', { expected_settings_sha256: changed.settings_sha256, settings: { font_size: 20, font_name: 'No Such Font Bivio Fixture' } }, 'INVALID_ARGUMENT');
assert.equal((await tool('get_settings')).values.font_size, 21);
await tool('set_settings', { expected_settings_sha256: changed.settings_sha256, settings: { font_size: settingsBefore.values.font_size, color_scheme: settingsBefore.values.color_scheme, line_spacing: settingsBefore.values.line_spacing } });
record('get_settings and set_settings: changes apply, stale and invalid patches change nothing');

const engines = (await tool('get_state')).engines;
if (!engines.includes('lualatex')) await tool('set_options', { engine: 'lualatex' }, 'ENGINE_UNAVAILABLE');
const stale = await client.callTool({ name: 'list_files', arguments: { session_id: '00000000-0000-4000-8000-000000000000' } });
assert.equal(stale.isError, true);
record('unavailable engines and stale sessions are refused');

let bindings = await tool('list_shortcuts');
const boldOf = (list) => list.shortcuts.find((s) => s.command === 'bold');
const setKeys = (command, key, modifiers, error) => tool('set_shortcut', { expected_settings_sha256: bindings.settings_sha256, command, key, modifiers }, error);
assert.equal(bindings.shortcuts.length, 12);
assert.equal(boldOf(bindings).display, 'Ctrl+B');
await setKeys('bold', 's', ['control'], 'SHORTCUT_CONFLICT');
await setKeys('bold', 'i', ['command'], 'SHORTCUT_CONFLICT');
await setKeys('bold', 'k', ['shift'], 'INVALID_ARGUMENT');
await setKeys('bold', 'k', ['command', 'shift']);
await setKeys('bold', 'l', ['control'], 'SETTINGS_CONFLICT');
bindings = await tool('list_shortcuts');
assert.equal(boldOf(bindings).display, 'Ctrl+Shift+K');
await setKeys('italic', 'k', ['control', 'shift'], 'SHORTCUT_CONFLICT');
await tool('set_shortcut', { expected_settings_sha256: bindings.settings_sha256, command: 'all', reset_to_default: true });
assert.equal(boldOf(await tool('list_shortcuts')).display, 'Ctrl+B');
record('shortcut tools set keys, refuse reserved, duplicate and stale ones, and restore the defaults');

// Saving: the file's Windows line endings stay, and another program's change is never overwritten.
const crlfFile = path.join(project, 'notes', 'crlf.tex');
await tool('create_file', { path: 'notes/crlf.tex', text: 'one\r\ntwo\r\n' });
await tool('open_file', { path: 'notes/crlf.tex' });
const crlf = await tool('read_file', { path: 'notes/crlf.tex' });
assert.equal(crlf.text, 'one\ntwo\n');
await tool('apply_edit', { path: 'notes/crlf.tex', expected_sha256: crlf.sha256, edits: [{ start_utf16: 4, length_utf16: 0, text: 'new\n' }] });
await tool('save_file');
assert.equal(await fs.readFile(crlfFile, 'utf8'), 'one\r\nnew\r\ntwo\r\n');
record('saving keeps Windows line endings');
for (let attempt = 1; ; attempt++) {
  const open = await tool('read_file', { path: 'notes/crlf.tex' });
  const theirs = `theirs ${attempt}\r\n`;
  await fs.writeFile(crlfFile, theirs);
  try {
    await tool('apply_edit', { path: 'notes/crlf.tex', expected_sha256: open.sha256, edits: [{ start_utf16: 0, length_utf16: 0, text: 'mine ' }] });
  } catch (e) {
    // The app noticed the disk change just before the edit: try again.
    if (attempt < 5 && String(e).includes('CONTENT_CONFLICT')) continue;
    throw e;
  }
  await tool('save_file', {}, 'DISK_CONFLICT');
  await tool('open_file', { path: 'report.tex' }, 'DISK_CONFLICT');
  await tool('compile', {}, 'DISK_CONFLICT');
  assert.equal((await tool('get_state')).open_file, 'notes/crlf.tex');
  assert.equal((await tool('read_file', { path: 'notes/crlf.tex' })).text, 'mine ' + open.text);
  assert.equal(await fs.readFile(crlfFile, 'utf8'), theirs);
  // The other program puts its change back: nothing is in conflict any more.
  await fs.writeFile(crlfFile, open.text.replaceAll('\n', '\r\n'));
  await tool('save_file');
  assert.equal(await fs.readFile(crlfFile, 'utf8'), ('mine ' + open.text).replaceAll('\n', '\r\n'));
  break;
}
await tool('open_file', { path: 'report.tex' });
record("a conflicting save is refused: the edits stay open and the other program's change stays on disk");

if (process.platform === 'win32') {
  // Minimized, the window draws nothing: a compile must still finish.
  const show = (how) => execFileSync('powershell.exe', ['-NoProfile', '-Command', `Add-Type -Namespace W -Name U -MemberDefinition '[DllImport("user32.dll")] public static extern bool ShowWindow(System.IntPtr h, int n); [DllImport("user32.dll")] public static extern bool IsIconic(System.IntPtr h);'; $h = (Get-Process bivio | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1).MainWindowHandle; [void][W.U]::ShowWindow($h, ${how}); Start-Sleep -Milliseconds 700; [W.U]::IsIconic($h)`], { encoding: 'utf8' }).trim();
  assert.equal(show(6), 'True', 'the window should be minimized');
  for (let i = 0; i < 2; i++) {
    const t = Date.now();
    assert.equal((await tool('compile')).success, true);
    assert.ok(Date.now() - t < 60000, 'compiling while minimized took too long');
  }
  assert.equal(show(9), 'False', 'the window should be back');
  record('compiling works while the window is minimized');
}

// Programs that connect and leave at once don't end the bridge for the next one.
if (process.platform === 'win32') {
  const pipe = socket ?? `\\\\.\\pipe\\bivio-agent-${process.env.USERNAME ?? os.userInfo().username}`;
  for (let i = 0; i < 25; i++) await new Promise((r) => { const c = net.connect(pipe, () => c.destroy()); c.on('error', () => {}); c.on('close', r); });
  assert.equal((await tool('get_state')).session_id, session);
  record('the bridge outlives clients that hang up');
}

// A symbol goes into a formula as it is, and gets $…$ outside one.
await tool('create_file', { path: 'notes/symbols.tex', text: 'Let $x + y$ be.\n' });
await tool('open_file', { path: 'notes/symbols.tex' });
const alpha = (await tool('search_symbols', { query: '\\alpha' })).symbols.find((s) => s.command === '\\alpha');
const brace = (await tool('search_symbols', { query: '\\{' })).symbols.find((s) => s.command === '\\{');
const put = async (id, at) => tool('insert_symbol', { expected_sha256: (await tool('read_file', { path: 'notes/symbols.tex' })).sha256, symbol_id: id, start_utf16: at, length_utf16: 0 });
await put(alpha.id, 'Let $x + '.length);
await put(brace.id, 0);
assert.match((await tool('read_file', { path: 'notes/symbols.tex' })).text, /^\$?\\\{\$?Let \$x \+ \\alpha y\$ be\.\n$/);
await tool('open_file', { path: 'report.tex' });
record('insert_symbol knows math from text, and keeps \\{ whole');

// Another program changes a file that isn't open: the PDF is out of date, and Auto compiles again.
// The files made above are noticed first, so the change below is the one that counts.
await new Promise((r) => setTimeout(r, 3000));
await tool('compile');
assert.equal((await tool('get_state')).pdf_current, true);
await fs.writeFile(path.join(project, 'notes', 'outside.tex'), 'From another program.\n');
const eventually = async (what, want) => {
  for (let i = 0; i < 60; i++) { if (want(await tool('get_state'))) return; await new Promise((r) => setTimeout(r, 250)); }
  assert.fail(what);
};
await eventually('a changed file must make the PDF out of date', (s) => !s.pdf_current);
assert.ok((await tool('list_files')).files.some((f) => f.path === 'notes/outside.tex'));
await tool('set_options', { auto: true });
await fs.writeFile(path.join(project, 'notes', 'outside.tex'), 'Changed by another program.\n');
await eventually('Auto must compile after a file changed', (s) => s.pdf_current && !s.building);
await tool('set_options', { auto: false });
record('files changed by other programs are listed and, with Auto, compiled');

// Opening another project while this one compiles: its PDF must not become the other's.
const second = project + ' Two';
await fs.cp(project, second, { recursive: true });
const secondMain = path.join(second, 'report.tex');
await fs.writeFile(secondMain, (await fs.readFile(secondMain, 'utf8')).replace(after, '\\author{Second Project}'));
await fs.rm(path.join(second, 'report.pdf'), { force: true });
await tool('set_options', { auto: true });
const first = await tool('read_file', { path: 'report.tex' });
await tool('apply_edit', { path: 'report.tex', expected_sha256: first.sha256, edits: [{ start_utf16: 0, length_utf16: 0, text: '% again\n' }] });
for (let i = 0; i < 100 && !(await tool('get_state')).building; i++) await new Promise((r) => setTimeout(r, 50));
session = (await tool('open_project', { path: second })).session_id;
const exportedSecond = await tool('export_pdf');
assert.equal(path.resolve(exportedSecond.path).toLowerCase(), path.resolve(second, 'report.pdf').toLowerCase());
const secondText = (await tool('get_pdf_text', { page: 1 })).text;
assert.ok(secondText.includes('Second Project') && !secondText.includes('Agent Report'), secondText.slice(0, 300));
record("switching projects during a compile doesn't mix up their PDFs");

// A PDF comes back as a project with editable source, which opens and compiles.
await tool('set_options', { auto: false });
const pdf = exportedSecond.path, rebuilt = project + ' Rebuilt';
await tool('import_pdf', { pdf_path: 'report.pdf', project_path: rebuilt }, 'INVALID_ARGUMENT');
await tool('import_pdf', { pdf_path: pdf, project_path: second }, 'ALREADY_EXISTS');
await tool('import_pdf', { pdf_path: path.join(second, 'none.pdf'), project_path: rebuilt }, 'INVALID_PDF');
const imported = await tool('import_pdf', { pdf_path: pdf, project_path: rebuilt });
assert.equal(imported.opened, true, JSON.stringify(imported));
assert.ok(imported.report.pages >= 3, JSON.stringify(imported.report));
session = imported.state.session_id;
assert.equal(path.resolve(imported.state.project_path).toLowerCase(), path.resolve(rebuilt).toLowerCase());
assert.equal(imported.state.importing_pdf, false);
const source = (await tool('read_file', { path: 'main.tex' })).text;
for (const expected of ['Second Project', '\\section{', '\\begin{document}']) assert.ok(source.includes(expected), `the rebuilt source has no ${expected}: ${source.slice(0, 1500)}`);
const rebuiltBuild = await tool('compile');
assert.equal(rebuiltBuild.success, true, JSON.stringify(rebuiltBuild));
assert.ok((await tool('get_pdf_text', { page: 1 })).text.includes('Second Project'));
record(`import_pdf: ${imported.report.pages} pages back as LaTeX, opened and compiled`);

// The import keeps its PDF, and an assistant can look at its pages and the rebuild's as images.
async function image(args) {
  const result = await client.callTool({ name: 'get_pdf_image', arguments: { session_id: session, ...args } });
  assert.ok(!result.isError, JSON.stringify(result.structuredContent));
  const picture = result.content.find((c) => c.type === 'image');
  assert.equal(picture?.mimeType, 'image/png');
  const png = Buffer.from(picture.data, 'base64');
  assert.equal(png.subarray(1, 4).toString(), 'PNG');
  const about = result.structuredContent;
  assert.ok(!('image_base64' in about) && about.width_px === png.readUInt32BE(16) && about.height_px === png.readUInt32BE(20), JSON.stringify(about));
  return { ...about, bytes: png.length };
}
assert.ok((await fs.readFile(path.join(rebuilt, 'original.pdf'))).equals(await fs.readFile(pdf)), 'the project keeps the imported PDF');
const original = await image({ path: 'original.pdf', page: 1 });
assert.equal(original.pdf, 'original.pdf');
assert.equal(original.pages, imported.report.pages);
assert.ok(original.height_px === 1568 && original.width_px < 1568, JSON.stringify(original));
assert.ok(original.bytes > 20000, `page 1 looks empty: ${original.bytes} bytes`);
const build = await image({ page: 1 });
assert.ok(build.pdf === 'build' && build.pdf_current === true && build.height_px === 1568, JSON.stringify(build));
const zoomed = await image({ path: 'original.pdf', page: 1, region: { x: 72, y: 600, width: 200, height: 100 } });
assert.ok(zoomed.width_px === 1568 && zoomed.height_px === 784 && zoomed.region.width === 200, JSON.stringify(zoomed));
await tool('get_pdf_image', { path: 'original.pdf', page: original.pages + 1 }, 'INVALID_RANGE');
await tool('get_pdf_image', { path: 'original.pdf', region: { x: 5000, y: 5000, width: 10, height: 10 } }, 'INVALID_RANGE');
await tool('get_pdf_image', { path: 'main.tex' }, 'INVALID_ARGUMENT');
await tool('get_pdf_image', { path: '../outside.pdf' }, 'OUTSIDE_PROJECT');
record(`get_pdf_image: the original's page and the rebuild's, whole and zoomed (${original.width_px}×${original.height_px})`);

await tool('set_options', { auto: true });
console.log(`\nAgent smoke test: ${passed.length} checks passed.`);
await client.close();
process.exit(0);
