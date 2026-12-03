'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { buildCatalog } = require('./update-component-catalog.cjs');
const repo = 'test/upstream';
const entries = [
  { repo: 'test/source', kind: 'source' },
  { repo, name: 'one', kind: 'uosc', assetPattern: '^one\\.zip$' },
  { repo, name: 'two', kind: 'ffmpeg', assetPattern: '^two\\.7z$' },
];
const now = new Date('2026-12-03T00:00:00Z');
const asset = name => ({
  name, state: 'uploaded', digest: 'sha256:' + 'a'.repeat(64),
  browser_download_url: 'https://github.com/' + repo + '/releases/download/v1/' + name,
});
const release = () => ({ tag_name: 'v1', assets: [asset('one.zip'), asset('two.7z')] });

test('one API request per binary repository with exact asset hashes', async () => {
  const requests = [];
  const catalog = await buildCatalog(entries, async slug => { requests.push(slug); return release(); }, now);
  assert.deepEqual(requests, [repo]);
  assert.equal(catalog.generated, now.toISOString());
  assert.deepEqual(catalog.releases[repo].assets.map(item => item.name), ['one.zip', 'two.7z']);
});

test('reject ambiguous assets, unofficial links and missing digests', async () => {
  for (const mutate of [
    result => result.assets.push(asset('one.zip')),
    result => { result.assets[0].browser_download_url = 'https://example.com/one.zip'; },
    result => { delete result.assets[0].digest; },
  ]) {
    const result = release();
    mutate(result);
    await assert.rejects(() => buildCatalog(entries, async () => result, now));
  }
});
