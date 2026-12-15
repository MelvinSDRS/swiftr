/** Facts the whole page shares. */
export const site = {
  name: 'Swiftr',
  title: 'Swiftr: Swift client for herdr-core, with chat mode for your Agents',
  description:
    'Swiftr is a Mac app that shows all your terminals and coding agents in one window, by machine and by project, and lets you read an agent’s work as a conversation.',
  repo: 'https://github.com/MelvinSDRS/swiftr',
  download: 'https://github.com/MelvinSDRS/swiftr/releases/latest',
  brew: 'brew install --cask melvinsdrs/tap/swiftr',
  herdr: 'https://herdr.dev',
} as const;

// What search engines read about the app.
export function softwareDetails(version: string, url: URL, description: string) {
  return {
    '@context': 'https://schema.org',
    '@type': 'SoftwareApplication',
    name: site.name,
    description,
    url,
    applicationCategory: 'DeveloperApplication',
    operatingSystem: 'macOS 26 or later',
    softwareVersion: version,
    downloadUrl: site.download,
    offers: { '@type': 'Offer', price: '0', priceCurrency: 'USD' },
  };
}
