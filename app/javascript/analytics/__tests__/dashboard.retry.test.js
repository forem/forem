/**
 * Retry-button UX tests for the analytics dashboard error UI.
 *
 * When the bundled /api/analytics/dashboard request fails, we render a
 * user-clickable "Retry" button that re-invokes the currently-active time
 * range (week/month/infinity). An automatic 1x retry on network-level
 * TypeErrors lives in `./client`.
 */

jest.mock('@utilities/locale', () => ({
  locale: jest.fn((key, opts = {}) => {
    if (key === 'core.dashboard_analytics_avg_read_time')
      return `avg. read time ${opts.seconds}s`;
    if (key === 'core.dashboard_analytics_unique_reactors')
      return `${opts.count} unique reactors`;
    return key.split('.').pop();
  }),
}));

const mockRender = jest.fn().mockResolvedValue(undefined);
const mockDestroy = jest.fn();
const MockApexCharts = jest.fn().mockImplementation(() => ({
  render: mockRender,
  destroy: mockDestroy,
}));

jest.mock('@utilities/apexChartsLoader', () => ({
  loadApexCharts: jest.fn(() => Promise.resolve(MockApexCharts)),
}));

jest.mock('../client', () => ({
  callDashboardAPI: jest.fn(),
}));

const { destroyCharts, initCharts, mountAnalytics } = require('../dashboard');
const { callDashboardAPI } = require('../client');
const { loadApexCharts } = require('@utilities/apexChartsLoader');
const { locale } = require('@utilities/locale');

function setupDOM() {
  document.body.innerHTML = `
    <div class="crayons-tabs crayons-tabs--analytics" data-analytics-controls>
      <ul class="crayons-tabs__list">
        <li><button class="crayons-tabs__item crayons-tabs__item--current" id="week-button" aria-current="page">Week</button></li>
        <li><button class="crayons-tabs__item" id="month-button">Month</button></li>
        <li><button class="crayons-tabs__item" id="infinity-button">Infinity</button></li>
      </ul>
    </div>
    <div hidden data-analytics-error role="status">
      Couldn’t load analytics.
      <button data-analytics-retry>Retry</button>
    </div>
    <div class="summary-stats" data-analytics-panel>
      <div><div id="readers-card"></div></div>
      <div><div id="reactions-card"></div></div>
      <div><div id="comments-card"></div></div>
      <div><div id="bookmarks-card"></div></div>
      <div><div id="followers-card"></div></div>
    </div>
    <div class="charts-container" data-analytics-panel><div id="readers-chart"></div></div>
    <div class="charts-container" data-analytics-panel><div id="reactions-chart"></div></div>
    <div class="charts-container" data-analytics-panel><div id="comments-chart"></div></div>
    <div class="charts-container" data-analytics-panel><div id="followers-chart"></div></div>
    <div id="referrers-chart"></div>
    <table><tbody id="referrers-container"></tbody></table>
    <div id="top-contributors-container"></div>
  `;
}

// Resolve after currently-queued microtasks so rejected promises have had a
// chance to propagate through dashboard's .catch handlers.
function flushMicrotasks() {
  return new Promise((resolve) => setTimeout(resolve, 0));
}

const emptyData = { historical: {}, referrers: { domains: [] } };
const retry = () => document.querySelector('[data-analytics-retry]').click();
const error = () => document.querySelector('[data-analytics-error]');

describe('Analytics loading and recovery', () => {
  beforeEach(() => {
    setupDOM();
    jest.clearAllMocks();
    callDashboardAPI.mockResolvedValue(emptyData);
  });

  afterEach(() => {
    destroyCharts();
    document.body.classList.remove('dashboard-analytics');
    document.body.innerHTML = '';
  });

  it.each([{ organizationId: 42 }, { articleId: 9, organizationId: 42 }])(
    'retries the same period and scope for %o, then restores focus and data',
    async (context) => {
      callDashboardAPI
        .mockResolvedValueOnce({ ...emptyData, start_date_floor: '2021-08-09' })
        .mockRejectedValueOnce(new Error('boom'));
      initCharts(context);
      await flushMicrotasks();
      const button = document.getElementById('infinity-button');
      button.click();
      await flushMicrotasks();
      expect(error().hidden).toBe(false);
      retry();
      expect(error().hidden).toBe(true);
      expect(document.activeElement).toBe(button);
      await flushMicrotasks();
      expect(callDashboardAPI).toHaveBeenCalledTimes(3);
      expect(callDashboardAPI.mock.calls[2][0].toISOString().slice(0, 10)).toBe(
        '2021-08-09',
      );
      expect(callDashboardAPI.mock.calls[2][1]).toEqual(context);
      expect(document.querySelector('.summary-stats').hidden).toBe(false);
      expect(
        document.querySelector('#readers-card .featured-stat').textContent,
      ).toBe('0');
    },
  );

  it('abbreviates large dashboard figures while preserving the post stats layout', async () => {
    const historical = {
      '2026-02-23': {
        page_views: { total: 2_111_111_111 },
        follows: { total: 22 },
        comments: { total: 42 },
        reactions: { total: 50, readinglist: 5 },
      },
    };
    callDashboardAPI.mockResolvedValue({ ...emptyData, historical });
    const summary = document.body;
    summary.classList.add('dashboard-analytics');
    initCharts({});
    await flushMicrotasks();
    const readers = () =>
      document.querySelector('#readers-card .featured-stat');
    expect(readers().querySelector('[aria-hidden]').textContent).toBe('2.11B');
    expect(readers().title).toBe('2,111,111,111');
    expect(readers().querySelector('.screen-reader-only').textContent).toBe(
      '2,111,111,111',
    );
    const [, options] = MockApexCharts.mock.calls.find(
      ([el]) => el.id === 'readers-chart',
    );
    expect(options.yaxis[0].labels.formatter(2_111_111_111)).toBe('2.11B');
    expect(options.yaxis[1].labels.formatter(4)).toBe('4s');
    expect(options.tooltip.y.formatter(2_111_111_111, { seriesIndex: 0 })).toBe(
      '2,111,111,111',
    );
    expect(options.tooltip.y.formatter(16, { seriesIndex: 1 })).toBe('16s');
    summary.classList.remove('dashboard-analytics');
    MockApexCharts.mockClear();
    initCharts({ articleId: 123 });
    await flushMicrotasks();
    expect(readers().textContent).toBe('2,111,111,111');
    expect(readers().childElementCount).toBe(0);
    const [, articleOptions] = MockApexCharts.mock.calls.find(
      ([el]) => el.id === 'readers-chart',
    );
    expect(articleOptions.yaxis[0].labels.formatter(2_111_111_111)).toBe(
      2_111_111_111,
    );
    expect(
      articleOptions.tooltip.y.formatter(2_111_111_111, { seriesIndex: 0 }),
    ).toBe('2,111,111,111');
    expect(articleOptions.tooltip.y.formatter(16, { seriesIndex: 1 })).toBe(
      '16s',
    );
  });

  it('uses exact counts for contributor labels even when a number is abbreviated', async () => {
    const contributor = {
      username: 'robin',
      comments_count: 1,
      reactions_count: 1_234_567,
      gems_count: 2,
    };
    callDashboardAPI.mockResolvedValueOnce({
      ...emptyData,
      top_contributors: [contributor],
    });
    initCharts({});
    await flushMicrotasks();

    const counts = document.querySelectorAll(
      '#top-contributors-container strong',
    );
    expect(counts).toHaveLength(3);
    expect(counts[0].textContent).toBe('2');
    expect(counts[1].querySelector('[aria-hidden]').textContent).toBe('1.23M');
    expect(counts[1].title).toBe('1,234,567');
    expect(counts[2].textContent).toBe('1');
    expect(locale).toHaveBeenCalledWith('core.top_contributors_comments', {
      count: 1,
    });
    expect(locale).toHaveBeenCalledWith('core.top_contributors_reactions', {
      count: 1_234_567,
    });
    expect(locale).toHaveBeenCalledWith('core.top_contributors_gems', {
      count: 2,
    });
  });

  it('keeps the visible height on failure and releases it on retry', async () => {
    const dashboard = document.createElement('main');
    dashboard.className = 'dashboard-analytics';
    dashboard.append(...document.body.children);
    document.body.append(dashboard);
    jest.spyOn(dashboard, 'getBoundingClientRect').mockReturnValue({
      top: -800,
      height: window.innerHeight + 2500,
    });
    callDashboardAPI.mockRejectedValueOnce(new Error('offline'));

    initCharts({});
    await flushMicrotasks();
    expect(error().hidden).toBe(false);
    expect(dashboard.style.getPropertyValue('--retry-height')).toBe(
      `${window.innerHeight + 800}px`,
    );
    retry();
    expect(dashboard.style.getPropertyValue('--retry-height')).toBe('');
    await flushMicrotasks();
    expect(error().hidden).toBe(true);
  });

  it('cancels superseded requests and ignores stale errors', async () => {
    let reject;
    callDashboardAPI.mockReturnValueOnce(
      new Promise((_, r) => {
        reject = r;
      }),
    );
    initCharts({});
    const signal = callDashboardAPI.mock.calls[0][2];
    document.getElementById('week-button').click();
    expect(callDashboardAPI).toHaveBeenCalledTimes(1);
    document.getElementById('month-button').click();
    expect(signal.aborted).toBe(true);
    reject(new Error('late failure'));
    await flushMicrotasks();
    expect(error().hidden).toBe(true);
    expect(
      document.getElementById('month-button').getAttribute('aria-current'),
    ).toBe('page');
  });

  it('requests the server lifetime floor when Infinity is selected before Week resolves and on retry', async () => {
    const { callDashboardAPI: actualCallDashboardAPI } =
      jest.requireActual('../client');
    const originalFetch = window.fetch;
    let finishWeek;
    const response = {
      ...emptyData,
      start_date_floor: '2018-01-01',
      historical: {
        '2018-01-01': {
          comments: { total: 1 },
          reactions: { total: 1, readinglist: 0 },
          page_views: { total: 12 },
          follows: { total: 0 },
        },
      },
    };
    window.fetch = jest
      .fn()
      .mockReturnValueOnce(
        new Promise((resolve) => {
          finishWeek = resolve;
        }),
      )
      .mockResolvedValueOnce({
        ok: false,
        status: 503,
        json: async () => ({ error: 'Unavailable' }),
      })
      .mockResolvedValueOnce({ ok: true, json: async () => response });
    callDashboardAPI.mockImplementation(actualCallDashboardAPI);

    try {
      initCharts({ organizationId: 42, articleId: 7 });
      document.getElementById('infinity-button').click();
      await flushMicrotasks();
      expect(window.fetch.mock.calls[0][1].signal.aborted).toBe(true);
      expect(error().hidden).toBe(false);

      retry();
      await flushMicrotasks();
      finishWeek({ ok: true, json: async () => emptyData });
      await flushMicrotasks();

      expect(window.fetch).toHaveBeenCalledTimes(3);
      expect(window.fetch.mock.calls[1][0]).toBe(
        '/api/analytics/dashboard?organization_id=42&article_id=7',
      );
      expect(window.fetch.mock.calls[2][0]).toBe(
        '/api/analytics/dashboard?organization_id=42&article_id=7',
      );
      expect(error().hidden).toBe(true);
      expect(
        document.querySelector('#readers-card .featured-stat').textContent,
      ).toBe('12');
    } finally {
      window.fetch = originalFetch;
    }
  });

  it('recovers from a runtime failure and repeated HTTP errors with one request per retry', async () => {
    loadApexCharts.mockRejectedValueOnce(new Error('runtime load failed'));
    initCharts({ articleId: 6 });
    await flushMicrotasks();
    expect(error().hidden).toBe(false);
    callDashboardAPI.mockRejectedValueOnce(new Error('server error'));
    retry();
    await flushMicrotasks();
    expect(error().hidden).toBe(false);
    retry();
    await flushMicrotasks();
    expect(error().hidden).toBe(true);
    expect(callDashboardAPI).toHaveBeenCalledTimes(3);
  });

  it('does not attach brushes after the user switches periods while chart.render is pending', async () => {
    const day = {
      comments: { total: 1 },
      reactions: { total: 1, readinglist: 0 },
      page_views: { total: 2 },
      follows: { total: 1 },
    };
    initCharts({});
    await flushMicrotasks();
    callDashboardAPI.mockResolvedValueOnce({
      ...emptyData,
      historical: { '2024-01-01': day },
    });
    let finish;
    const render = new Promise((resolve) => {
      finish = resolve;
    });
    mockRender
      .mockReturnValueOnce(render)
      .mockReturnValueOnce(render)
      .mockReturnValueOnce(render)
      .mockReturnValueOnce(render);
    document.getElementById('infinity-button').click();
    await flushMicrotasks();
    expect(mockRender).toHaveBeenCalledTimes(4);
    document.getElementById('week-button').click();
    finish();
    await flushMicrotasks();
    expect(document.querySelector('[id^="brush-"]')).toBeNull();
    expect(document.querySelector('[data-chart-table-for]')).toBeNull();
    expect(mockDestroy).toHaveBeenCalledTimes(4);
  });

  it('reads the correct owner after a swap, deduplicates mounts, and resets the date floor', async () => {
    document.body.dataset.userStatus = 'logged-in';
    document.body.insertAdjacentHTML(
      'afterbegin',
      '<a id="article" data-article-id="7" data-organization-id="32"></a>',
    );
    callDashboardAPI.mockResolvedValueOnce({
      ...emptyData,
      start_date_floor: '2022-07-01',
    });
    mountAnalytics();
    mountAnalytics();
    await flushMicrotasks();
    expect(callDashboardAPI).toHaveBeenCalledTimes(1);
    expect(callDashboardAPI.mock.calls[0][1]).toEqual({
      articleId: '7',
      organizationId: '32',
    });
    setupDOM();
    document.body.insertAdjacentHTML(
      'afterbegin',
      '<nav class="analytics-nav"><a aria-current="page" data-organization-id="99"></a></nav>',
    );
    mountAnalytics();
    document.getElementById('infinity-button').click();
    await flushMicrotasks();
    expect(callDashboardAPI.mock.calls[2][1]).toEqual({ organizationId: '99' });
    expect(callDashboardAPI.mock.calls[2][0]).toBeUndefined();
  });
});
