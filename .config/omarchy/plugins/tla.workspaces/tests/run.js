// node tests/run.js : unit tests for WorkspaceModel.js (strips the QML .pragma line)
const fs = require('fs'), path = require('path'), assert = require('assert');
const src = fs.readFileSync(path.join(__dirname, '..', 'WorkspaceModel.js'), 'utf8').replace(/^\.pragma.*$/m, '');
const M = new Function(src + '; return { parseSlots, parseMode, placement, label, labelStyle, tooltip, needsRefresh, slotIndex, eventWorkspace };')();
const slots = M.parseSlots('0\tAOC A\n1\tAOC B\n2\tAOC C\n3\tAOC D\n');
let n = 0; const t = (name, fn) => { fn(); n++; };
t('parse', () => assert.deepStrictEqual(slots, { 0: 'AOC A', 1: 'AOC B', 2: 'AOC C', 3: 'AOC D' }));
t('parse junk', () => assert.deepStrictEqual(M.parseSlots('x\tA\n-1\tB\n\n2\t\n1.5\tC\n4\t<b>X</b>'), { 4: '<b>X</b>' }));
t('mode default', () => { assert.strictEqual(M.parseMode(''), 'decade'); assert.strictEqual(M.parseMode('split\n'), 'split'); });
t('slot index', () => { assert.strictEqual(M.slotIndex(10, 10), 0); assert.strictEqual(M.slotIndex(11, 10), 1); assert.strictEqual(M.slotIndex(40, 10), 3); });
t('home', () => assert.strictEqual(M.placement(22, 'AOC C', slots, 'decade', ['AOC A', 'AOC C']).displaced, false));
t('borrowed, owner gone', () => assert.deepStrictEqual(M.placement(12, 'AOC C', slots, 'decade', ['AOC A', 'AOC C']), { displaced: true, owner: 'AOC B', ownerConnected: false }));
t('moved, owner present', () => assert.deepStrictEqual(M.placement(12, 'AOC C', slots, 'decade', ['AOC B', 'AOC C']), { displaced: true, owner: 'AOC B', ownerConnected: true }));
t('split never displaced', () => assert.strictEqual(M.placement(12, 'AOC C', slots, 'split', []).displaced, false));
t('no slot', () => assert.strictEqual(M.placement(55, 'AOC C', slots, 'decade', []).displaced, false));
t('unknown host', () => assert.strictEqual(M.placement(12, '', slots, 'decade', []).displaced, false));
t('labels', () => { assert.strictEqual(M.label(11, false), '1'); assert.strictEqual(M.label(20, false), '0'); assert.strictEqual(M.label(12, true), '12'); });
t('label style', () => { assert.strictEqual(M.labelStyle(undefined), 'position'); assert.strictEqual(M.labelStyle('junk'), 'position'); assert.strictEqual(M.labelStyle('Number'), 'number'); });
t('real numbers', () => { assert.strictEqual(M.label(11, false, 0, 'number'), '11'); assert.strictEqual(M.label(20, false, 0, 'number'), '20'); assert.strictEqual(M.label(3, false, 0, 'number'), '3'); assert.strictEqual(M.label(20, false, 0, 'position'), '0'); assert.strictEqual(M.label(12, true, 0, 'position'), '12'); });
t('tooltips', () => { assert.strictEqual(M.tooltip(12, { displaced: false }), 'Workspace 12'); assert.ok(M.tooltip(12, { displaced: true, owner: 'AOC B', ownerConnected: false }).includes('(AOC B) is disconnected')); assert.ok(M.tooltip(12, { displaced: true, owner: '', ownerConnected: true }).includes('an unknown display')); });
t('refresh events', () => {
  for (const e of ['monitoradded', 'monitoraddedv2', 'monitorremoved', 'monitorremovedv2', 'moveworkspacev2', 'changeworkspaceid', 'configreloaded'])
    { assert.strictEqual(M.needsRefresh(e, false), true, e); assert.strictEqual(M.needsRefresh(e, true), true, e); }
  assert.strictEqual(M.needsRefresh('workspacev2', true), true);
  assert.strictEqual(M.needsRefresh('workspacev2', false), false);
  assert.strictEqual(M.needsRefresh('workspacev2', undefined), false);
  for (const e of ['workspace', 'moveworkspace', 'focusedmon', 'focusedmonv2', 'activewindow', 'openwindow', '', undefined, null])
    assert.strictEqual(M.needsRefresh(e, true), false, String(e));
});
t('event payloads, both Hyprland forms', () => {
  assert.deepStrictEqual(M.eventWorkspace('5,5'), { id: 5, name: '5', special: false, numbered: true });
  assert.deepStrictEqual(M.eventWorkspace('-98,special:scratch'), { id: 0, name: 'scratch', special: true, numbered: false });
  assert.deepStrictEqual(M.eventWorkspace('special:scratch,special:scratch'), { id: 0, name: 'scratch', special: true, numbered: false });
  assert.deepStrictEqual(M.eventWorkspace('-1337,notes'), { id: 0, name: 'notes', special: false, numbered: false });
  assert.deepStrictEqual(M.eventWorkspace('notes,notes'), { id: 0, name: 'notes', special: false, numbered: false });
  assert.deepStrictEqual(M.eventWorkspace('12,12'), { id: 12, name: '12', special: false, numbered: true });
  assert.deepStrictEqual(M.eventWorkspace(undefined), { id: 0, name: '', special: false, numbered: false });
});
t('refresh on special or named payloads', () => {
  for (const d of ['-98,special:scratch', 'special:scratch,special:scratch', 'notes,notes', '-1337,notes'])
    { assert.strictEqual(M.needsRefresh('workspacev2', false, d), true, d); assert.strictEqual(M.needsRefresh('createworkspacev2', false, d), true, d); }
  assert.strictEqual(M.needsRefresh('workspacev2', false, '12,12'), false);
  assert.strictEqual(M.needsRefresh('workspacev2', true, '12,12'), true);
  assert.strictEqual(M.needsRefresh('createworkspacev2', true, '12,12'), false);
  assert.strictEqual(M.needsRefresh('workspace', true, 'special:x'), false);
});
console.log(`ok ${n} tests`);
