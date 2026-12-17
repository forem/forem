import { webcrypto } from 'crypto';
import { getBillboard, shuffleBillboardGroups } from '../packs/billboard';
import { executeBBScripts } from '../packs/billboardAfterRenderActions';

describe('getBillboard', () => {
  let originalFetch;
  beforeEach(() => {
    originalFetch = global.fetch;
    global.Honeybadger = { notify: jest.fn() };
    document.body.innerHTML = `
      <div>
        <div class="js-billboard-container" data-async-url="/bb/sidebar_left"></div>
        <div class="js-billboard-container" data-async-url="/bb/sidebar_left_2"></div>
      </div>
    `;
    // Mock localStorage
    const localStorageMock = (function () {
      let store = {};
      return {
        getItem (key) {
          return store[key] || null;
        },
        setItem (key, value) {
          store[key] = value.toString();
        },
        clear () {
          store = {};
        },
        removeItem (key) {
          delete store[key];
        },
      };
    })();
    Object.defineProperty(window, 'localStorage', {
      value: localStorageMock,
    });
  });

  afterEach(() => {
    global.fetch = originalFetch;
  });

  test('should make a call to the correct placement url', async () => {
    global.fetch = jest.fn(() =>
      Promise.resolve({
        text: () => Promise.resolve('<div>Some HTML content</div>'),
      }),
    );

    await getBillboard();

    expect(global.fetch).toHaveBeenCalledWith('/bb/sidebar_left');
    expect(global.fetch).toHaveBeenCalledWith('/bb/sidebar_left_2');
  });

  test('should execute scripts in the fetched content', async () => {
    global.fetch = jest.fn(() =>
      Promise.resolve({
        text: () =>
          Promise.resolve(
            '<script>window.someGlobalVar = "test";</script><script>window.someOtherGlobalVar = "test2";</script>',
          ),
      }),
    );

    await getBillboard();

    expect(window.someGlobalVar).toBe('test');
    expect(window.someOtherGlobalVar).toBe('test2');
  });

  test('should handle fetch errors gracefully', async () => {
    global.fetch = jest.fn(() => Promise.reject(new Error('NetworkError')));

    await getBillboard();

    expect(global.Honeybadger.notify).not.toHaveBeenCalled();
  });

  test('should report non-network errors to Honeybadger', async () => {
    global.fetch = jest.fn(() => Promise.reject(new Error('Some other error')));

    await getBillboard();

    expect(global.Honeybadger.notify).toHaveBeenCalledWith(
      new Error('Some other error'),
    );
  });

  test('should clone and re-insert script tags in fetched content', async () => {
    global.fetch = jest.fn(() =>
      Promise.resolve({
        text: () =>
          Promise.resolve(
            '<script type="text/javascript">console.log("test")</script>',
          ),
      }),
    );

    await getBillboard();

    const scriptElements = document.querySelectorAll(
      '.js-billboard-container script',
    );
    expect(scriptElements.length).toBe(2);
    scriptElements.forEach((script) => {
      expect(script.type).toEqual('text/javascript');
      expect(script.innerHTML).toEqual('console.log("test")');
    });
  });

  test('should add current URL parameters to asyncUrl if bb_test_placement_area exists', async () => {
    delete window.location;
    window.location = new URL(
      'http://example.com?bb_test_placement_area=post_sidebar&bb_test_id=1',
    );

    document.body.innerHTML = `
      <div>
        <div class="js-billboard-container" data-async-url="/bb/post_sidebar"></div>
      </div>
    `;

    global.fetch = jest.fn(() =>
      Promise.resolve({
        text: () => Promise.resolve('<div>Some HTML content</div>'),
      }),
    );

    await getBillboard();

    expect(global.fetch).toHaveBeenCalledWith(
      '/bb/post_sidebar?bb_test_placement_area=post_sidebar&bb_test_id=1',
    );
  });

  test('should have null content if dismissal SKU matches', async () => {
    window.localStorage.setItem(
      'dismissal_skus_triggered',
      JSON.stringify(['sku123']),
    );

    global.fetch = jest.fn(() =>
      Promise.resolve({
        text: () =>
          Promise.resolve(
            '<div class="js-billboard" data-dismissal-sku="sku123">Billboard Content</div>',
          ),
      }),
    );

    await getBillboard();

    expect(document.querySelector('.js-billboard-container div')).toBe(null);
  });

  test('should display billboard content if there is no matching dismissal SKU', async () => {
    window.localStorage.setItem(
      'dismissal_skus_triggered',
      JSON.stringify(['sku999']),
    );

    global.fetch = jest.fn(() =>
      Promise.resolve({
        text: () =>
          Promise.resolve(
            '<div class="js-billboard" data-dismissal-sku="sku123">Billboard Content</div>',
          ),
      }),
    );

    await getBillboard();

    const billboardContent = document.querySelector(
      '.js-billboard-container div',
    );
    expect(
      billboardContent.closest('.js-billboard-container').style.display,
    ).toBe(''); // Not marked as display none
  });

  test('should allow specific data attributes but remove disallowed attributes', async () => {
    global.fetch = jest.fn(() =>
      Promise.resolve({
        text: () =>
          Promise.resolve(
            '<div class="js-billboard" data-id="123">Billboard Content</div>',
          ),
      }),
    );

    await getBillboard();

    const billboard = document.querySelector('.js-billboard');
    expect(billboard).not.toBeNull();

    // 1. Mutate with an allowed attribute
    billboard.setAttribute('data-is-billboard-visible', 'true');
    // 2. Mutate with a disallowed attribute
    billboard.setAttribute('data-evil-hack', 'hack');

    // MutationObserver callback is asynchronous, so we wait for the next tick
    await new Promise((resolve) => setTimeout(resolve, 0));

    expect(billboard.getAttribute('data-is-billboard-visible')).toBe('true');
    expect(billboard.getAttribute('data-evil-hack')).toBeNull();
  });

  test('creates an anonymous visitor ID and records article tags when a billboard allows it', async () => {
    // jsdom doesn't provide Web Crypto, which every supported browser has.
    Object.defineProperty(window, 'crypto', {
      value: webcrypto,
      configurable: true,
    });
    localStorage.clear();
    document.body.innerHTML = `
      <article id="article-show-container" data-article-tags="javascript,webdev"></article>
      <div class="js-billboard-container" data-async-url="/bb/post_comments"></div>
    `;
    global.fetch = jest.fn(() =>
      Promise.resolve({
        text: () =>
          Promise.resolve(
            '<div class="js-billboard" data-display-unit data-id="1" data-viewer-country="US" data-anonymous-tracking-allowed="true">Billboard Content</div>',
          ),
      }),
    );

    await getBillboard();

    expect(document.querySelector('.js-billboard').dataset.viewerCountry).toBe('US');
    expect(localStorage.getItem('anonymous_visitor_id')).toBeTruthy();
    expect(
      Object.keys(JSON.parse(localStorage.getItem('anonymous_visitor_tag_views'))),
    ).toEqual(['javascript', 'webdev']);
  });

  test('attributes every billboard, including plain-template ones, to the article on the page', async () => {
    document.body.innerHTML = `
      <article id="article-show-container" data-article-id="42"></article>
      <div class="js-billboard-container" data-async-url="/bb/post_comments"></div>
    `;
    global.fetch = jest.fn(() =>
      Promise.resolve({
        text: () =>
          Promise.resolve(
            '<div data-display-unit data-id="1" data-article-id="">Plain template billboard</div>',
          ),
      }),
    );

    await getBillboard();

    expect(document.querySelector('[data-display-unit]').dataset.articleId).toBe('42');
  });

  test('does not create an anonymous visitor ID when no billboard allows it', async () => {
    localStorage.clear();
    document.body.innerHTML = `
      <article id="article-show-container" data-article-tags="javascript,webdev"></article>
      <div class="js-billboard-container" data-async-url="/bb/post_comments"></div>
    `;
    global.fetch = jest.fn(() =>
      Promise.resolve({
        text: () =>
          Promise.resolve(
            '<div class="js-billboard" data-display-unit data-id="1" data-viewer-country="FR">Billboard Content</div>',
          ),
      }),
    );

    await getBillboard();

    expect(localStorage.getItem('anonymous_visitor_id')).toBeNull();
    expect(localStorage.getItem('anonymous_visitor_tag_views')).toBeNull();
  });
});

describe('executeBBScripts', () => {
  let container;

  beforeEach(() => {
    container = document.createElement('div');
    document.body.appendChild(container);
  });

  afterEach(() => {
    document.body.removeChild(container);
  });

  test('should execute script when script tag is present', () => {
    container.innerHTML = '<script>window.someGlobalVar = "executed";</script>';

    executeBBScripts(container);

    expect(window.someGlobalVar).toBe('executed');
  });

  test('should skip null or undefined script elements', () => {
    container.innerHTML = '<script>window.someGlobalVar = "executed";</script>';
    const spiedGetElementsByTagName = jest
      .spyOn(container, 'getElementsByTagName')
      .mockReturnValue([null, undefined]);

    executeBBScripts(container);

    expect(spiedGetElementsByTagName).toBeCalled();
  });

  test('should copy attributes of original script element', () => {
    container.innerHTML =
      '<script type="text/javascript" async>window.someGlobalVar = "executed";</script>';

    executeBBScripts(container);

    const newScript = container.querySelector('script');
    expect(newScript.type).toBe('text/javascript');
  });

  test('should remove the original script element', () => {
    container.innerHTML = '<script>window.someGlobalVar = "executed";</script>';

    executeBBScripts(container);

    const allScripts = container.getElementsByTagName('script');
    expect(allScripts.length).toBe(1);
  });

  test('should insert the new script element at the same position as the original', () => {
    container.innerHTML =
      '<div></div><script>window.someGlobalVar = "executed";</script><div></div>';

    executeBBScripts(container);

    const middleChild = container.children[1];
    expect(middleChild.tagName).toBe('SCRIPT');
    expect(middleChild.textContent).toBe('window.someGlobalVar = "executed";');
  });

  test('rewrites hardcoded Twitch parent domain on live stream billboard iframes after script execution', () => {
    container.innerHTML = `
      <div id="player-container-post-101"></div>
      <script>
        (function() {
          const pc = document.getElementById("player-container-post-101");
          const iframe = document.createElement("iframe");
          iframe.src = "https://player.twitch.tv/?channel=mlh&parent=dev.to&autoplay=true&muted=true";
          pc.appendChild(iframe);
        })();
      </script>
    `;

    executeBBScripts(container);

    const iframe = container.querySelector('#player-container-post-101 iframe');
    expect(iframe).not.toBeNull();
    expect(new URL(iframe.getAttribute('src')).searchParams.getAll('parent')).toEqual([
      window.location.hostname,
    ]);
  });

  test('rewrites hardcoded Twitch parent domain when an already-cached countdown billboard inserts its iframe later', async () => {
    container.innerHTML = '<div id="player-container-feed-202"></div>';

    executeBBScripts(container);

    const pc = container.querySelector('#player-container-feed-202');
    const iframe = document.createElement('iframe');
    iframe.src =
      'https://player.twitch.tv/?channel=mlh&parent=dev.to&autoplay=true&muted=true';
    pc.appendChild(iframe);

    await Promise.resolve();

    expect(new URL(iframe.getAttribute('src')).searchParams.getAll('parent')).toEqual([
      window.location.hostname,
    ]);
  });
});

describe('shuffleBillboardGroups', () => {
  const groupHTML = `
    <div class="js-bb-shuffle-group">
      <div id="primary" data-async-url="/bb/post_sidebar"></div>
      <div id="secondary" data-async-url="/bb/post_sidebar_secondary"></div>
    </div>
  `;
  const order = () =>
    [...document.querySelector('.js-bb-shuffle-group').children].map(
      (el) => el.id,
    );

  afterEach(() => {
    jest.restoreAllMocks();
  });

  test('swaps primary and secondary slots when the coin flip is low', () => {
    document.body.innerHTML = groupHTML;
    jest.spyOn(Math, 'random').mockReturnValue(0.1);

    shuffleBillboardGroups();

    expect(order()).toEqual(['secondary', 'primary']);
  });

  test('keeps the original order when the coin flip is high', () => {
    document.body.innerHTML = groupHTML;
    jest.spyOn(Math, 'random').mockReturnValue(0.9);

    shuffleBillboardGroups();

    expect(order()).toEqual(['primary', 'secondary']);
  });

  test('only shuffles a group once', () => {
    document.body.innerHTML = groupHTML;
    jest.spyOn(Math, 'random').mockReturnValue(0.1);

    shuffleBillboardGroups();
    shuffleBillboardGroups();

    expect(order()).toEqual(['secondary', 'primary']);
  });
});
