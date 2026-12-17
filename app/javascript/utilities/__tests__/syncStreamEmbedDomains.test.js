import {
  matchesAllowedHost,
  getEmbedParentDomains,
  rewriteStreamEmbedUrl,
  syncStreamEmbedIframe,
  syncStreamEmbedIframesIn,
  syncAndObserveStreamEmbeds,
  cleanupDisconnectedStreamEmbedObservers,
  cleanupAllStreamEmbedObservers,
} from '../syncStreamEmbedDomains';

describe('syncStreamEmbedDomains', () => {
  afterEach(() => {
    cleanupAllStreamEmbedObservers();
    document.body.innerHTML = '';
  });

  describe('matchesAllowedHost', () => {
    it('matches exact domains and subdomains case-insensitively', () => {
      expect(matchesAllowedHost('twitch.tv', ['twitch.tv'])).toBe(true);
      expect(matchesAllowedHost('player.twitch.tv', ['twitch.tv'])).toBe(true);
      expect(matchesAllowedHost('PLAYER.TWITCH.TV', ['twitch.tv'])).toBe(true);
      expect(matchesAllowedHost('clips.twitch.tv', ['twitch.tv'])).toBe(true);
    });

    it('rejects lookalike/spoofed hostnames', () => {
      expect(matchesAllowedHost('evil-twitch.tv', ['twitch.tv'])).toBe(false);
      expect(matchesAllowedHost('twitch.tv.attacker.com', ['twitch.tv'])).toBe(
        false,
      );
      expect(matchesAllowedHost('', ['twitch.tv'])).toBe(false);
    });
  });

  describe('getEmbedParentDomains', () => {
    it('returns the current hostname on a top-level custom domain', () => {
      const fakeWin = {
        location: {
          hostname: 'blog.mlh.com',
          ancestorOrigins: [],
        },
      };

      expect(getEmbedParentDomains(fakeWin)).toEqual(['blog.mlh.com']);
    });

    it('includes unique ancestorOrigins hostnames when framed', () => {
      const fakeWin = {
        location: {
          hostname: 'blog.mlh.com',
          ancestorOrigins: [
            'https://blog.mlh.com',
            'https://outer.partner.dev:8443',
            'null',
          ],
        },
      };

      expect(getEmbedParentDomains(fakeWin)).toEqual([
        'blog.mlh.com',
        'outer.partner.dev',
      ]);
    });

    it('falls back to document.referrer when inside an iframe without ancestorOrigins', () => {
      const fakeWin = {
        location: {
          hostname: 'blog.mlh.com',
        },
        self: {},
        top: {},
        document: {
          referrer: 'https://portal.mlh.io/events',
        },
      };

      expect(getEmbedParentDomains(fakeWin)).toEqual([
        'blog.mlh.com',
        'portal.mlh.io',
      ]);
    });

    it('ignores document.referrer on top-level windows', () => {
      const sameObj = {};
      const fakeWin = {
        location: {
          hostname: 'blog.mlh.com',
        },
        self: sameObj,
        top: sameObj,
        document: {
          referrer: 'https://www.google.com/',
        },
      };

      expect(getEmbedParentDomains(fakeWin)).toEqual(['blog.mlh.com']);
    });
  });

  describe('rewriteStreamEmbedUrl', () => {
    const customDomainWin = {
      location: {
        href: 'https://blog.mlh.com/welcome-post',
        hostname: 'blog.mlh.com',
        origin: 'https://blog.mlh.com',
        ancestorOrigins: [],
      },
    };

    it('rewrites hardcoded Twitch player parent to the current custom domain', () => {
      const original =
        'https://player.twitch.tv/?channel=ThePracticalDev&parent=dev.to&autoplay=true&muted=true';
      const rewritten = rewriteStreamEmbedUrl(original, customDomainWin);
      const parsed = new URL(rewritten);

      expect(parsed.hostname).toBe('player.twitch.tv');
      expect(parsed.searchParams.get('channel')).toBe('ThePracticalDev');
      expect(parsed.searchParams.get('autoplay')).toBe('true');
      expect(parsed.searchParams.get('muted')).toBe('true');
      expect(parsed.searchParams.getAll('parent')).toEqual(['blog.mlh.com']);
    });

    it('adds parent when missing from a Twitch player or clips URL', () => {
      const rewritten = rewriteStreamEmbedUrl(
        'https://clips.twitch.tv/embed?clip=CoolClip&autoplay=false',
        customDomainWin,
      );
      expect(new URL(rewritten).searchParams.getAll('parent')).toEqual([
        'blog.mlh.com',
      ]);
    });

    it('replaces multiple stale Twitch parent parameters with the current domain(s)', () => {
      const framedWin = {
        location: {
          href: 'https://blog.mlh.com/post',
          hostname: 'blog.mlh.com',
          origin: 'https://blog.mlh.com',
          ancestorOrigins: ['https://embedder.example.org'],
        },
      };
      const rewritten = rewriteStreamEmbedUrl(
        'https://www.twitch.tv/embed/mlh/chat?parent=dev.to&parent=old.example.com',
        framedWin,
      );

      expect(new URL(rewritten).searchParams.getAll('parent')).toEqual([
        'blog.mlh.com',
        'embedder.example.org',
      ]);
    });

    it('returns the exact original string when Twitch parent already matches', () => {
      const original =
        'https://player.twitch.tv/?parent=blog.mlh.com&channel=mlh&autoplay=true';
      expect(rewriteStreamEmbedUrl(original, customDomainWin)).toBe(original);
    });

    it('rewrites YouTube live chat embed_domain and existing origin parameters', () => {
      const chatUrl =
        'https://www.youtube.com/live_chat?v=abcdefghijk&embed_domain=dev.to';
      const rewrittenChat = rewriteStreamEmbedUrl(chatUrl, customDomainWin);
      expect(new URL(rewrittenChat).searchParams.get('embed_domain')).toBe(
        'blog.mlh.com',
      );

      const playerUrl =
        'https://www.youtube.com/embed/abcdefghijk?autoplay=1&enablejsapi=1&origin=https%3A%2F%2Fdev.to';
      const rewrittenPlayer = rewriteStreamEmbedUrl(playerUrl, customDomainWin);
      expect(new URL(rewrittenPlayer).searchParams.get('origin')).toBe(
        'https://blog.mlh.com',
      );
    });

    it('leaves standard YouTube embeds without origin/embed_domain and Streamyard URLs untouched', () => {
      const ytUrl = 'https://www.youtube.com/embed/abcdefghijk?autoplay=1&mute=1';
      expect(rewriteStreamEmbedUrl(ytUrl, customDomainWin)).toBe(ytUrl);

      const syUrl = 'https://streamyard.com/e/12345';
      expect(rewriteStreamEmbedUrl(syUrl, customDomainWin)).toBe(syUrl);
    });

    it('does not touch lookalike domains or non-http protocols', () => {
      const spoofed =
        'https://evil-twitch.tv/?channel=foo&parent=dev.to';
      expect(rewriteStreamEmbedUrl(spoofed, customDomainWin)).toBe(spoofed);

      const jsUrl = 'javascript:alert(1)';
      expect(rewriteStreamEmbedUrl(jsUrl, customDomainWin)).toBe(jsUrl);
    });
  });

  describe('syncStreamEmbedIframesIn & syncAndObserveStreamEmbeds', () => {
    const customDomainWin = {
      location: {
        href: 'https://blog.mlh.com/my-article',
        hostname: 'blog.mlh.com',
        origin: 'https://blog.mlh.com',
        ancestorOrigins: [],
      },
    };

    it('updates mismatched Twitch iframes in place without touching already-matching iframes', () => {
      document.body.innerHTML = `
        <iframe id="stale" src="https://player.twitch.tv/?channel=mlh&parent=dev.to"></iframe>
        <iframe id="fresh" src="https://player.twitch.tv/?channel=mlh&parent=blog.mlh.com"></iframe>
      `;

      const stale = document.getElementById('stale');
      const fresh = document.getElementById('fresh');
      const setAttrSpy = jest.spyOn(fresh, 'setAttribute');

      const count = syncStreamEmbedIframesIn(document, customDomainWin);

      expect(count).toBe(1);
      expect(new URL(stale.getAttribute('src')).searchParams.get('parent')).toBe(
        'blog.mlh.com',
      );
      expect(setAttrSpy).not.toHaveBeenCalled();
    });

    it('syncs a single iframe element directly', () => {
      const iframe = document.createElement('iframe');
      iframe.setAttribute(
        'src',
        'https://player.twitch.tv/?channel=mlh&parent=dev.to',
      );

      expect(syncStreamEmbedIframe(iframe, customDomainWin)).toBe(true);
      expect(
        new URL(iframe.getAttribute('src')).searchParams.get('parent'),
      ).toBe('blog.mlh.com');
    });

    it('observes empty live stream player containers and rewrites dynamically injected Twitch iframes', async () => {
      document.body.innerHTML = `
        <div id="player-container-post-42"></div>
      `;
      const container = document.getElementById('player-container-post-42');

      syncAndObserveStreamEmbeds(document, { win: customDomainWin });
      expect(container.dataset.streamDomainObserved).toBe('true');

      // Simulate an already-persisted pre-deploy billboard script inserting a Twitch iframe with parent=dev.to
      const iframe = document.createElement('iframe');
      iframe.src =
        'https://player.twitch.tv/?channel=mlh&parent=dev.to&autoplay=true&muted=true';
      container.appendChild(iframe);

      // MutationObserver callbacks run as microtasks
      await Promise.resolve();

      expect(
        new URL(iframe.getAttribute('src')).searchParams.getAll('parent'),
      ).toEqual(['blog.mlh.com']);
      // One-shot observer disconnects and cleans up its marker after the iframe is inserted
      expect(container.dataset.streamDomainObserved).toBeUndefined();
    });

    it('cleans up observers whose containers were detached during InstantClick navigation', () => {
      document.body.innerHTML = `
        <div id="player-container-feed-7"></div>
      `;
      const container = document.getElementById('player-container-feed-7');

      syncAndObserveStreamEmbeds(document, { win: customDomainWin });
      expect(container.dataset.streamDomainObserved).toBe('true');

      container.remove();
      cleanupDisconnectedStreamEmbedObservers();

      expect(container.dataset.streamDomainObserved).toBeUndefined();
    });
  });
});
