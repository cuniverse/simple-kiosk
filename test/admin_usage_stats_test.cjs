// Run with: node test/admin_usage_stats_test.cjs
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const html = fs.readFileSync(path.join(__dirname, '../assets/admin/index.html'), 'utf8');
const script = html.match(/<script>([\s\S]*?)<\/script>/)[1];
new vm.Script(script);
const source = script.slice(script.indexOf("const usageWeekdays="),
  script.indexOf('function renderUsageKpis('));
const context = vm.createContext({});
vm.runInContext(source, context);
const plain = value => JSON.parse(JSON.stringify(value));

// Presets count today as the last day of the range.
assert.deepEqual(plain(context.usagePresetRange(1, new Date(2026, 10, 11))),
  {from: '2026-11-11', to: '2026-11-11'});
assert.deepEqual(plain(context.usagePresetRange(30, new Date(2026, 10, 11))),
  {from: '2026-10-13', to: '2026-11-11'});
assert.deepEqual(plain(context.usagePresetRange(7, new Date(2026, 0, 3))),
  {from: '2025-12-28', to: '2026-01-03'});

assert.equal(context.usageDuration(45), '45초');
assert.equal(context.usageDuration(120), '2분');
assert.equal(context.usageDuration(83), '1분 23초');
assert.equal(context.usageDuration(3 * 3600 + 20 * 60 + 5), '3시간 20분');
assert.equal(context.usagePercent(1, 0), '–');
assert.equal(context.usagePercent(1, 4), '25%');
assert.equal(context.usagePercent(1, 40), '2.5%');
assert.equal(context.usagePercent(0, 40), '0%');

// The axis maximum always has a whole-number midpoint.
for (const [value, max] of [[0, 2], [1, 2], [7, 8], [10, 10], [11, 12], [113, 120], [640, 800], [1104, 1200]]) {
  assert.equal(context.usageNiceMax(value), max, `niceMax(${value})`);
  assert.equal(max % 2, 0);
}

const days = (from, count, sessions = 1) => Array.from({length: count}, (_, index) => {
  const date = new Date(`${from}T00:00:00`);
  date.setDate(date.getDate() + index);
  return {date: context.usageDay(date), sessions};
});
let result = context.usageBuckets(days('2026-11-01', 30));
assert.equal(result.mode, 'day');
assert.equal(result.buckets.length, 30);
// 2026-11-11 is a Wednesday; weeks run Monday to Sunday.
result = context.usageBuckets(days('2026-11-11', 90, 2));
assert.equal(result.mode, 'week');
assert.deepEqual(plain(result.buckets[0]), {from: '2026-11-11', to: '2026-11-15', sessions: 10});
assert.deepEqual(plain(result.buckets[1]), {from: '2026-11-16', to: '2026-11-22', sessions: 14});
assert.equal(context.usageBucketLabel(result.buckets[1], 'week'), '11/16~11/22');
assert.equal(context.usageBucketLabel({from: '2026-11-11', to: '2026-11-11'}, 'day'), '11/11 (수)');
result = context.usageBuckets(days('2024-01-01', 1096));
assert.equal(result.mode, 'month');
assert.equal(result.buckets.length, 36);
assert.equal(result.buckets[1].sessions, 29); // February 2024
assert.equal(context.usageBucketLabel(result.buckets[1], 'month'), '2024년 2월');

const summary = plain(context.usageSummary({
  bounceSeconds: 10,
  daily: days('2026-11-01', 10),
  totals: {sessions: 40, bounceSessions: 10, engagedSessions: 30, durationSeconds: 1800,
    engagedDurationSeconds: 1800, menuSelections: 75, uptimeSeconds: 36000, activeDays: 8},
}));
assert.deepEqual(summary.map(item => item.value), ['40회', '1분', '2.5개', '25%', '5.0%']);
assert.match(summary[0].note, /하루 평균 4\.0회 · 이용한 날 8일/);
const empty = plain(context.usageSummary({
  bounceSeconds: 10, daily: [],
  totals: {sessions: 0, bounceSessions: 0, engagedSessions: 0, durationSeconds: 0,
    engagedDurationSeconds: 0, menuSelections: 0, uptimeSeconds: 0, activeDays: 0},
}));
assert.deepEqual(empty.map(item => item.value), ['0회', '–', '–', '–', '–']);
console.log('admin usage stats helpers ok');
