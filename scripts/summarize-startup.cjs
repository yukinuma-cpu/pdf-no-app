const fs = require('node:fs');
const path = require('node:path');

function* files(directory) {
  for (const entry of fs.readdirSync(directory, { withFileTypes: true })) {
    const file = path.join(directory, entry.name);
    if (entry.isDirectory()) yield* files(file);
    else if (entry.isFile()) yield file;
  }
}

function one(items, description) {
  if (items.length !== 1) {
    throw new Error('Expected one ' + description + ', found ' + items.length);
  }
  return items[0];
}

function android(results) {
  const file = one(results.filter(file => file.endsWith('-benchmarkData.json')), 'benchmark JSON');
  const { benchmarks } = JSON.parse(fs.readFileSync(file, 'utf8'));
  return ['cold', 'warm'].map(mode => {
    const test = one(benchmarks.filter(test => test.name === mode + 'Startup'), mode + ' benchmark');
    const metrics = [['timeToInitialDisplayMs', test.metrics.timeToInitialDisplayMs?.runs]];
    if (test.metrics.timeToFullDisplayMs) {
      metrics.push(['timeToFullDisplayMs', test.metrics.timeToFullDisplayMs.runs]);
    }
    return [mode, metrics];
  });
}

function summarize(runs) {
  if (!Array.isArray(runs) || runs.length < 5 || runs.some(run => !Number.isFinite(run) || run < 0)) {
    throw new Error('Expected at least five valid timing measurements');
  }
  const sorted = [...runs].sort((a, b) => a - b);
  const middle = Math.floor(sorted.length / 2);
  const median = sorted.length % 2 === 0 ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle];
  return { runs_ms: runs, median_ms: median };
}

const [platform, directory] = process.argv.slice(2);
if (platform !== 'android') throw new Error('Expected android');
const results = [...files(directory)];
const measurements = android(results);
const report = Object.fromEntries(measurements.map(([mode, metrics]) => [
  mode,
  Object.fromEntries(metrics.map(([name, runs]) => [name, summarize(runs)])),
]));
const json = JSON.stringify(report, null, 2) + '\n';
fs.writeFileSync('startup.json', json);
if (process.env.GITHUB_STEP_SUMMARY) {
  fs.appendFileSync(process.env.GITHUB_STEP_SUMMARY, '\n### Startup (' + platform + ')\n\n~~~json\n' + json + '~~~\n');
}
