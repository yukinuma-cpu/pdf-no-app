const fs = require('node:fs');
const path = require('node:path');
const { execFileSync } = require('node:child_process');

function* files(directory) {
  for (const entry of fs.readdirSync(directory, { withFileTypes: true })) {
    const file = path.join(directory, entry.name);
    if (entry.name.endsWith('.xcresult')) yield file;
    else if (entry.isDirectory()) yield* files(file);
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

function xcresult(results) {
  const bundles = results.filter(file => file.endsWith('.xcresult'));
  if (bundles.length) return one(bundles, 'xcresult bundle');

  const archives = results.filter(file => file.endsWith('.zip')).filter(file =>
    /\.xcresult\//.test(execFileSync('unzip', ['-Z1', file], { encoding: 'utf8' }))
  );
  fs.mkdirSync('startup-xcresult');
  execFileSync('unzip', ['-q', one(archives, 'xcresult archive'), '-d', 'startup-xcresult']);
  return one([...files('startup-xcresult')].filter(file => file.endsWith('.xcresult')), 'extracted xcresult bundle');
}

function values(field) {
  return field?._values ?? [];
}

function ios(results) {
  const bundle = xcresult(results);
  function read(id) {
    const args = ['xcresulttool', 'get', 'object', '--legacy', '--path', bundle, '--format', 'json'];
    if (id) args.push('--id', id);
    return JSON.parse(execFileSync('xcrun', args, { encoding: 'utf8', maxBuffer: 32 * 1024 * 1024 }));
  }
  function* tests(group) {
    for (const test of values(group.tests).concat(values(group.subtests))) {
      if (test.summaryRef) yield test;
      else yield* tests(test);
    }
  }

  const testRefs = values(read().actions).flatMap(action => {
    const id = action.actionResult?.testsRef?.id?._value;
    if (!id) return [];
    return values(read(id).summaries).flatMap(plan =>
      values(plan.testableSummaries).flatMap(target => [...tests(target)])
    );
  });
  return ['cold', 'warm'].map(mode => {
    const name = mode === 'cold' ? 'testColdStartup' : 'testWarmStartup';
    const test = one(testRefs.filter(test => test.name?._value === name || test.name?._value === name + '()'), name);
    const metrics = values(read(test.summaryRef.id._value).performanceMetrics)
      .filter(metric => metric.unitOfMeasurement?._value === 's')
      .map(metric => [
        metric.displayName._value,
        values(metric.measurements).map(value => Number(value._value) * 1000),
      ]);
    if (!metrics.length) throw new Error('Missing XCTest timing metrics for ' + name);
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
if (platform !== 'android' && platform !== 'ios') throw new Error('Expected android or ios');
const results = [...files(directory)];
const measurements = (platform === 'android' ? android : ios)(results);
const report = Object.fromEntries(measurements.map(([mode, metrics]) => [
  mode,
  Object.fromEntries(metrics.map(([name, runs]) => [name, summarize(runs)])),
]));
const json = JSON.stringify(report, null, 2) + '\n';
fs.writeFileSync('startup.json', json);
if (process.env.GITHUB_STEP_SUMMARY) {
  fs.appendFileSync(process.env.GITHUB_STEP_SUMMARY, '\n### Startup (' + platform + ')\n\n~~~json\n' + json + '~~~\n');
}

