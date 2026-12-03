'use strict';

async function buildCatalog(entries, getLatestRelease, now = new Date()) {
  const releases = {};
  const upstream = new Map();
  for (const entry of entries.filter(item => item.kind !== 'source')) {
    if (!upstream.has(entry.repo)) {
      const release = await getLatestRelease(entry.repo);
      if (release.draft || release.prerelease || !/^[A-Za-z0-9._-]{1,100}$/.test(release.tag_name)) {
        throw new Error('Invalid public tag for ' + entry.repo);
      }
      upstream.set(entry.repo, release);
      releases[entry.repo] = { tag_name: release.tag_name, assets: [] };
    }

    const release = upstream.get(entry.repo);
    const matcher = new RegExp(entry.assetPattern);
    const matches = release.assets.filter(asset => matcher.test(asset.name));
    if (matches.length !== 1) throw new Error('Expected one release asset for ' + entry.name);
    const { name, browser_download_url, digest, state } = matches[0];
    const expected = 'https://github.com/' + entry.repo + '/releases/download/' + release.tag_name + '/' + name;
    if (state !== 'uploaded' || !/^[A-Za-z0-9._-]{1,160}$/.test(name) ||
        browser_download_url !== expected || !/^sha256:[a-f0-9]{64}$/.test(digest)) {
      throw new Error('Invalid published asset metadata for ' + entry.name);
    }
    releases[entry.repo].assets.push({ name, browser_download_url, digest });
  }
  return { format: 1, generated: now.toISOString(), releases };
}

async function syncCatalog({ github, context, core }) {
  const repo = context.repo;
  const manifest = require('../portable_config/maintenance/manifest.json');
  const catalog = await buildCatalog(manifest.entries, async slug => {
    const [owner, repo] = slug.split('/');
    const { data } = await github.rest.repos.getLatestRelease({ owner, repo });
    return data;
  });
  const path = 'updates/components.json';
  const { data: current } = await github.rest.repos.getContent({ ...repo, path, ref: 'main' });
  const previous = JSON.parse(Buffer.from(current.content, 'base64').toString('utf8'));
  const age = Date.parse(catalog.generated) - Date.parse(previous.generated);
  if (age >= 0 && age < 20 * 60 * 60 * 1000 &&
      JSON.stringify(previous.releases) === JSON.stringify(catalog.releases)) {
    return core.info('Component catalog is current');
  }
  await github.rest.repos.createOrUpdateFileContents({
    ...repo, path, branch: 'main', sha: current.sha,
    message: 'chore: refresh component update catalog',
    content: Buffer.from(JSON.stringify(catalog, null, 2) + '\n').toString('base64'),
  });
}

module.exports = { buildCatalog, syncCatalog };
