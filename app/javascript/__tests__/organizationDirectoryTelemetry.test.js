describe('organization directory telemetry', () => {
  function visit() {
    document.body.innerHTML = `<main id="org-directory">
      <form class="org-dir-inputs">
        <input name="status" value="all"><input name="category" value=""><input name="q" value="private">
      </form>
      <section class="org-dir-section--featured">
        <div data-directory-card data-showcase="true" data-verified="false"><a href="/acme"><span>Acme</span></a></div>
      </section>
      <nav class="org-dir-tabs"><a href="/orgs?status=verified&q=private">Verified</a></nav>
      <nav class="org-dir-pills"><a href="/orgs?category=devops">DevOps</a></nav>
    </main>`;
  }

  function initialize() {
    jest.isolateModules(() => require('../../assets/javascripts/organization_directory'));
  }

  beforeEach(() => {
    history.replaceState(null, '', '/orgs?q=private');
    window.ahoy = { track: jest.fn() };
    visit();
  });

  afterEach(() => {
    document.body.replaceChildren();
    history.replaceState(null, '', '/');
    delete window.ahoy;
    delete window.__orgDirInitialLoadTracked;
    jest.restoreAllMocks();
  });

  it('records one view per directory with only the hostname and query presence', () => {
    jest.spyOn(document, 'referrer', 'get').mockReturnValue('https://example.org/from?q=private');
    initialize();
    initialize();
    expect(window.ahoy.track.mock.calls).toEqual([['Org directory view', {
      referrer_host: 'example.org', status: 'all', category: null, has_query: true,
    }]]);
    visit();
    initialize();
    expect(window.ahoy.track).toHaveBeenCalledTimes(2);
  });

  it('records the rendered search context after InstantClick changes the URL', () => {
    document.querySelector('[name=category]').value = 'devops';
    initialize();
    initialize();
    history.pushState(null, '', '/acme');
    document.querySelector('a span').click();
    expect(window.ahoy.track).toHaveBeenCalledTimes(2);
    expect(window.ahoy.track).toHaveBeenLastCalledWith('Org directory card click', {
      slug: 'acme', section: 'featured', showcase: true, verified: false,
      category: 'devops', has_query: true,
    });
  });

  it('uses normalized form inputs when the URL contains arbitrary values', () => {
    history.replaceState(null, '', '/orgs?status=unknown&category=arbitrary&q=ignored');
    document.querySelector('[name=status]').value = 'verified';
    document.querySelector('[name=q]').value = '  ';
    initialize();
    expect(window.ahoy.track).toHaveBeenCalledWith('Org directory view', {
      referrer_host: null, status: 'verified', category: null, has_query: false,
    });
  });

  it('attaches click listeners when the referrer is malformed', () => {
    jest.spyOn(document, 'referrer', 'get').mockReturnValue('invalid url');
    initialize();
    expect(window.ahoy.track).toHaveBeenCalledWith('Org directory view', expect.objectContaining({
      referrer_host: null,
    }));
    document.querySelector('a span').click();
    expect(window.ahoy.track).toHaveBeenLastCalledWith('Org directory card click', expect.any(Object));
  });

  it('records the selected value for each filter', () => {
    initialize();
    document.querySelector('.org-dir-tabs a').click();
    document.querySelector('.org-dir-pills a').click();
    expect(window.ahoy.track.mock.calls.slice(1)).toEqual([
      ['Org directory filter click', { kind: 'status', value: 'verified' }],
      ['Org directory filter click', { kind: 'category', value: 'devops' }],
    ]);
  });

  it('works without Ahoy', () => {
    delete window.ahoy;
    initialize();
    document.querySelector('a span').click();
    document.querySelector('.org-dir-tabs a').click();
  });

  it('uses current hostname instead of stale referrer on repeat InstantClick visits', () => {
    jest.spyOn(document, 'referrer', 'get').mockReturnValue('https://example.org/from');
    initialize();
    visit();
    initialize();
    expect(window.ahoy.track).toHaveBeenLastCalledWith('Org directory view', expect.objectContaining({
      referrer_host: window.location.hostname,
    }));
  });

  it('uses current hostname when initial navigation entry was a different path', () => {
    jest.spyOn(document, 'referrer', 'get').mockReturnValue('https://example.org/from');
    const origGetEntries = window.performance.getEntriesByType;
    window.performance.getEntriesByType = jest.fn(() => [{ name: `${window.location.origin}/some-post` }]);
    try {
      initialize();
      expect(window.ahoy.track).toHaveBeenCalledWith('Org directory view', expect.objectContaining({
        referrer_host: window.location.hostname,
      }));
    } finally {
      window.performance.getEntriesByType = origGetEntries;
    }
  });
});
