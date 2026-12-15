import type { ExportedHandler, Fetcher } from '@cloudflare/workers-types';
import { site, softwareDetails } from './src/lib/site.ts';

declare const HTMLRewriter: typeof import('@cloudflare/workers-types').HTMLRewriter;
declare const Response: typeof import('@cloudflare/workers-types').Response;
declare const caches: typeof import('@cloudflare/workers-types').caches;

interface Release {
  version: string;
  items: string[];
}

async function publishedRelease(): Promise<Release> {
  const options = { headers: { 'User-Agent': 'swiftr.dev' }, signal: AbortSignal.timeout(3000) };
  const response = await fetch('https://api.github.com/repos/MelvinSDRS/swiftr/releases/latest', options);
  if (response.status === 403 || response.status === 429) {
    // Cloudflare locations can share GitHub's anonymous API quota. The app's
    // update feed carries the same Markdown and needs no API calls.
    const feed = await fetch(`${site.download}/download/appcast.xml`, options);
    if (!feed.ok) throw new Error(`Swiftr update feed failed (${feed.status})`);
    const xml = await feed.text();
    const version = xml.match(/<sparkle:shortVersionString>([\d.]+)<\/sparkle:shortVersionString>/)?.[1];
    const body = xml.match(/<description [^>]*><!\[CDATA\[([\s\S]*?)\]\]><\/description>/)?.[1];
    return parseRelease(version, body);
  }
  if (!response.ok) throw new Error(`GitHub release request failed (${response.status})`);
  const { tag_name, body } = await response.json() as { tag_name: string; body: string };
  return parseRelease(tag_name.replace(/^v/, ''), body);
}

// scripts/release.sh publishes Markdown. Show only its first section, even
// when a release contains just improvements or bug fixes.
function parseRelease(version?: string, body = ''): Release {
  const section = body.split(/^## /m)[1] ?? '';
  const items = Array.from(section.matchAll(/^- (.+)$/gm), ([, item]) => item.replace(/\\([<>])/g, '$1'));
  if (!version || !/^\d+(?:\.\d+)*$/.test(version) || !items.length) throw new Error('Invalid Swiftr release');
  return { version, items };
}

async function latestRelease() {
  // Keep the last good result longer than the refresh interval for GitHub outages.
  const key = 'https://swiftr.dev/.cache/release';
  const previous = await caches.default.match(key)
    .then(cached => cached?.json<{ release: Release | null; retryAt: number }>())
    .catch(error => console.warn(error));
  if (previous && previous.retryAt > Date.now()) return previous.release;

  let release = previous?.release ?? null;
  let ttl = 300;
  try {
    release = await publishedRelease();
  } catch (error) {
    console.warn(error);
    ttl = 60;
  }
  await caches.default.put(key, Response.json({ release, retryAt: Date.now() + ttl * 1000 }, {
    headers: { 'Cache-Control': 'public, max-age=86400' },
  })).catch(error => console.warn(error));
  return release;
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname !== '/' || request.method !== 'GET') return env.ASSETS.fetch(request);

    // A static asset's ETag cannot validate HTML that changes between deploys.
    const page = await env.ASSETS.fetch(url);
    if (page.status !== 200) return page;
    const release = await latestRelease();
    const result = new Response(page.body, page);
    result.headers.delete('ETag');
    result.headers.delete('Last-Modified');
    result.headers.set('Cache-Control', 'no-store');
    if (!release) return result;

    const about = softwareDetails(release.version, new URL(url.origin), site.description);
    return new HTMLRewriter()
      .on('[data-release-version]', {
        element(el) { el.setInnerContent(release.version); },
      })
      .on('[data-release-notes]', {
        element(el) {
          el.setInnerContent('');
          for (const item of release.items) {
            el.append('<li class="ruled">', { html: true });
            el.append(item);
            el.append('</li>', { html: true });
          }
        },
      })
      .on('script[type="application/ld+json"]', {
        element(el) { el.setInnerContent(JSON.stringify(about), { html: true }); },
      })
      .transform(result);
  },
} satisfies ExportedHandler<{ ASSETS: Fetcher }>;
