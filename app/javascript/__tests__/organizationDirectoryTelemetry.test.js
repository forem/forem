describe('organization directory telemetry', () => {
  function visit() {
    document.body.innerHTML = `<main id="org-directory">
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

  it('records a nested card click once with the current search context', () => {
    initialize();
    initialize();
    history.replaceState(null, '', '/orgs?category=devops&q=%20');
    document.querySelector('a span').click();
    expect(window.ahoy.track).toHaveBeenCalledTimes(2);
    expect(window.ahoy.track).toHaveBeenLastCalledWith('Org directory card click', {
      slug: 'acme', section: 'featured', showcase: true, verified: false,
      category: 'devops', has_query: false,
    });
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
});
