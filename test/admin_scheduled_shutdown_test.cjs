// Run with: node test/admin_scheduled_shutdown_test.cjs
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const html = fs.readFileSync(path.join(__dirname, '../assets/admin/index.html'), 'utf8');
const script = html.match(/<script>([\s\S]*?)<\/script>/)[1];
new vm.Script(script); // Whole web admin script must parse cleanly.

assert.match(html, /data-section="scheduledShutdown"/);
assert.match(html, /id="scheduledShutdownStatus"/);
assert.match(html, /id="openScheduledShutdownSettings"/);

const helperStart = script.indexOf('// 예약 자동 종료');
const helperEnd = script.indexOf('function renderScheduledShutdownStatus(');
assert.ok(helperStart >= 0 && helperEnd > helperStart, 'scheduled shutdown helpers present');

const coreSource = [
  script.slice(script.indexOf('const clone='), script.indexOf('function clearSession(')),
  script.slice(script.indexOf('function normalizeGallerySources('), script.indexOf('function ensureShape(')),
  script.slice(helperStart, helperEnd),
].join('\n');

const context = vm.createContext({
  uiThemes: [],
  uiAppearancePaths: [],
  languageSelectionThemeKeys: [],
});
vm.runInContext(coreSource, context);

for (const valid of ['00:00', '08:05', '22:00', '23:59', ' 21:30 ']) {
  assert.equal(context.isValidScheduledShutdownTime(valid), true, valid);
}
for (const invalid of ['', '9:30', '24:00', '22:60', 'abc', null, undefined]) {
  assert.equal(context.isValidScheduledShutdownTime(invalid), false, String(invalid));
}

assert.match(context.scheduledShutdownStatusText(null), /확인할 수 없습니다/);
assert.match(context.scheduledShutdownStatusText({supported: false, enabled: true, time: '22:00'}), /Windows PC/);
assert.match(context.scheduledShutdownStatusText({supported: true, enabled: false, time: '22:00'}), /사용 안 함/);
assert.equal(
  context.scheduledShutdownStatusText({
    supported: true,
    enabled: true,
    time: '21:30',
    nextShutdownLocal: '2026-12-01 21:30',
  }),
  '매일 21:30 자동 종료 사용 중 · 다음 종료 예정: 2026-12-01 21:30',
);
assert.match(
  context.scheduledShutdownStatusText({
    supported: true,
    enabled: true,
    time: '21:30',
    lastError: '권한 없음',
  }),
  /최근 오류: 권한 없음/,
);

const defaults = {schemaVersion: 2, scheduledShutdown: {enabled: false, time: '22:00'}};
const validConfig = {scheduledShutdown: {enabled: true, time: ' 21:45 '}};
context.validateScheduledShutdownConfig(validConfig, defaults);
assert.equal(validConfig.scheduledShutdown.time, '21:45');

const disabledEmpty = {scheduledShutdown: {enabled: false, time: ''}};
context.validateScheduledShutdownConfig(disabledEmpty, defaults);
assert.equal(disabledEmpty.scheduledShutdown.time, '22:00');

assert.throws(
  () => context.validateScheduledShutdownConfig({scheduledShutdown: {enabled: true, time: ''}}, defaults),
  /HH:mm/,
);
assert.throws(
  () => context.validateScheduledShutdownConfig({scheduledShutdown: {enabled: false, time: '25:00'}}, defaults),
  /HH:mm/,
);

const normalized = context.normalizeConfig({languages: [{id: 'ko', label: '한국어', topics: [{id: 't', label: '주제', items: []}]}]});
assert.deepEqual(JSON.parse(JSON.stringify(normalized.scheduledShutdown)), {enabled: false, time: '22:00'});

const unchangedOverride = JSON.parse(JSON.stringify(
  context.buildConfigOverride(defaults, {schemaVersion: 2, scheduledShutdown: {enabled: false, time: '22:00'}}),
));
assert.deepEqual(unchangedOverride, {schemaVersion: 2});

const changedOverride = JSON.parse(JSON.stringify(
  context.buildConfigOverride(defaults, {schemaVersion: 2, scheduledShutdown: {enabled: true, time: '21:30'}}),
));
assert.deepEqual(changedOverride, {
  schemaVersion: 2,
  scheduledShutdown: {enabled: true, time: '21:30'},
});

console.log('Admin scheduled shutdown checks passed');
