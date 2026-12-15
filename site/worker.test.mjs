import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { Miniflare, Response, convertV4MiniflareOptions } from 'miniflare';

test('the home page follows published releases without another build', async (t) => {
  const html = readFileSync('dist/index.html', 'utf8');
  let status = 503;
  let calls = 0;
  const worker = new Miniflare(convertV4MiniflareOptions({
    modules: true,
    scriptPath: '.wrangler/test/worker.js',
    compatibilityDate: '2026-11-17',
    serviceBindings: {
      ASSETS: () => new Response(html, { headers: { 'Content-Type': 'text/html', ETag: 'static' } }),
    },
    outboundService(request) {
      if (request.url.endsWith('/download/appcast.xml')) {
        return new Response(`<sparkle:shortVersionString>9.4.20</sparkle:shortVersionString>
          <description sparkle:format="markdown"><![CDATA[## Bug Fixes\n- Restored.]]></description>`);
      }
      calls++;
      if (status !== 200) return new Response(null, { status });
      return Response.json({
        tag_name: 'v9.4.19',
        body: "## What's New\r\n- Fresh & tidy\r\n- \\<script\\>\r\n\r\n## Improvements\r\n- Hidden",
      });
    },
  }));
  t.after(() => worker.dispose());

  const cache = (await worker.getCaches()).default;
  async function expire() {
    const key = 'https://swiftr.dev/.cache/release';
    const entry = await (await cache.match(key)).json();
    await cache.put(key, Response.json({ ...entry, retryAt: 0 }, {
      headers: { 'Cache-Control': 'public, max-age=86400' },
    }));
  }

  async function page(version) {
    const response = await worker.dispatchFetch('https://swiftr.dev/');
    assert.equal(response.status, 200);
    assert.equal(response.headers.get('etag'), null);
    const text = await response.text();
    assert.ok(text.includes(`"softwareVersion":"${version}"`));
    assert.deepEqual([...text.matchAll(/<span data-release-version[^>]*>(.*?)<\/span>/g)].map(m => m[1]), [version, version]);
    return text.match(/<ul data-release-notes[^>]*>(.*?)<\/ul>/s)[1];
  }

  await page(html.match(/"softwareVersion":"([0-9.]+)"/)[1]);
  await expire();
  status = 200;
  const notes = await page('9.4.19');
  assert.equal(notes, '<li class="ruled">Fresh &amp; tidy</li><li class="ruled">&lt;script&gt;</li>');
  status = 503;
  assert.equal(await page('9.4.19'), notes);
  assert.equal(calls, 2);
  await expire();
  assert.equal(await page('9.4.19'), notes);
  assert.equal(calls, 3);
  await expire();
  status = 429;
  assert.equal(await page('9.4.20'), '<li class="ruled">Restored.</li>');
});
