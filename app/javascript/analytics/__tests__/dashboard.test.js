import { destroyCharts, initCharts } from '../dashboard';

// Mock locale utility
jest.mock('@utilities/locale', () => ({
  locale: jest.fn((key, opts = {}) => {
    if (key === 'core.dashboard_analytics_avg_read_time') return `avg. read time ${opts.seconds}s`;
    if (key === 'core.dashboard_analytics_unique_reactors') return `${opts.count} unique reactors`;
    if (key === 'core.dashboard_analytics_chart_aria_label') {
      return `${opts.title} chart from ${opts.start} to ${opts.end}`;
    }
    if (key === 'core.dashboard_analytics_chart_aria_label_single') {
      return `${opts.title} chart for ${opts.date}`;
    }
    if (key === 'core.dashboard_analytics_chart_range_aria_label') {
      return `${opts.title} date range selector`;
    }
    return key.split('.').pop();
  }),
}));

// Capture ApexCharts constructor calls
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

// Build sample historical data spanning 120 days
function buildHistoricalData(days) {
  const data = {};
  const now = new Date();
  for (let i = days - 1; i >= 0; i--) {
    const d = new Date(now);
    d.setDate(d.getDate() - i);
    const key = d.toISOString().split('T')[0];
    data[key] = {
      comments: { total: Math.floor(Math.random() * 5) },
      reactions: {
        total: 5, like: 3, readinglist: 1, unicorn: 1,
        exploding_head: 0, raised_hands: 0, fire: 0,
      },
      page_views: { total: 50 + i, average_read_time_in_seconds: 30 },
      follows: { total: i % 10 === 0 ? 1 : 0 },
    };
  }
  return data;
}

const mockHistoricalData = buildHistoricalData(120);
const mockTotalsData = {
  comments: { total: 50 },
  reactions: { total: 100, like: 60, readinglist: 10, unicorn: 20, exploding_head: 5, raised_hands: 3, fire: 2, unique_reactors: 25 },
  page_views: { total: 5000, average_read_time_in_seconds: 35 },
  follows: { total: 15 },
};
const mockReferrersData = { domains: [{ domain: 'google.com', count: 100 }] };
const mockTopContributorsData = [
  { user_id: 1, username: 'alice', name: 'Alice', profile_image: '/img/alice.png', reactions_count: 5, comments_count: 2, score: 11 },
  { user_id: 2, username: 'bob', name: 'Bob', profile_image: '/img/bob.png', reactions_count: 3, comments_count: 0, score: 3 },
];
const mockFollowerEngagementData = { total_followers: 200, engaged_followers: 30, ratio: 15.0 };

function bundle(overrides = {}) {
  return {
    historical: mockHistoricalData,
    totals: mockTotalsData,
    referrers: mockReferrersData,
    top_contributors: mockTopContributorsData,
    follower_engagement: mockFollowerEngagementData,
    ...overrides,
  };
}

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
      <div><div id="readers-card" class="py-3"><div class="analytics-loading crayons-scaffold-loading"></div></div></div>
      <div><div id="reactions-card" class="py-3"><div class="analytics-loading crayons-scaffold-loading"></div></div></div>
      <div><div id="comments-card" class="py-3"><div class="analytics-loading crayons-scaffold-loading"></div></div></div>
      <div><div id="bookmarks-card" class="py-3"><div class="analytics-loading crayons-scaffold-loading"></div></div></div>
      <div><div id="followers-card" class="py-3"><div class="analytics-loading crayons-scaffold-loading"></div></div></div>
    </div>
    <div class="charts-container" data-analytics-panel><div id="readers-chart"><div class="analytics-loading crayons-scaffold-loading"></div></div></div>
    <div class="charts-container" data-analytics-panel><div id="reactions-chart"><div class="analytics-loading crayons-scaffold-loading"></div></div></div>
    <div class="charts-container" data-analytics-panel><div id="comments-chart"><div class="analytics-loading crayons-scaffold-loading"></div></div></div>
    <div class="charts-container" data-analytics-panel><div id="followers-chart"><div class="analytics-loading crayons-scaffold-loading"></div></div></div>
    <div id="referrers-chart"><div class="analytics-loading crayons-scaffold-loading"></div></div>
    <table><tbody id="referrers-container"></tbody></table>
    <div id="top-contributors-container"><div class="analytics-loading crayons-scaffold-loading"></div></div>
  `;
}

async function flushPromises() {
  await new Promise((resolve) => setTimeout(resolve, 0));
  await new Promise((resolve) => setTimeout(resolve, 0));
}

describe('Analytics Dashboard – Brush/Zoom for Infinity', () => {
  const { callDashboardAPI } = require('../client');

  beforeEach(() => {
    setupDOM();
    MockApexCharts.mockClear();
    mockRender.mockClear();
    mockDestroy.mockClear();
    callDashboardAPI.mockResolvedValue(bundle());
  });

  test('week/month charts use category x-axis without brush', async () => {
    initCharts({});
    await flushPromises();

    const {calls} = MockApexCharts.mock;
    const mainChartCalls = calls.filter(([, opts]) => opts.chart.type !== 'donut');

    mainChartCalls.forEach(([, opts]) => {
      expect(opts.xaxis.type).toBeUndefined();
      expect(opts.xaxis.categories).toBeDefined();
      expect(opts.chart.brush).toBeUndefined();
      expect(opts.chart.zoom.enabled).toBe(false);
    });

    expect(document.getElementById('brush-readers-chart')).toBeNull();
    expect(document.getElementById('brush-reactions-chart')).toBeNull();
    expect(document.getElementById('brush-comments-chart')).toBeNull();
    expect(document.getElementById('brush-followers-chart')).toBeNull();
  });

  test('infinity charts use datetime x-axis with brush navigators', async () => {
    initCharts({});
    await flushPromises();
    MockApexCharts.mockClear();

    document.getElementById('infinity-button').click();
    await flushPromises();

    const {calls} = MockApexCharts.mock;
    const mainCalls = calls.filter(([, opts]) => opts.chart.id && opts.chart.id.startsWith('main-'));
    const brushCalls = calls.filter(([, opts]) => opts.chart.brush && opts.chart.brush.enabled);

    expect(mainCalls.length).toBe(4);
    expect(brushCalls.length).toBe(4);

    mainCalls.forEach(([, opts]) => {
      expect(opts.xaxis.type).toBe('datetime');
      expect(opts.xaxis.min).toBeDefined();
      expect(opts.xaxis.max).toBeDefined();
      expect(opts.chart.zoom.enabled).toBe(true);
      expect(opts.chart.toolbar.show).toBe(true);
    });

    const brushTargets = brushCalls.map(([, opts]) => opts.chart.brush.target).sort();
    expect(brushTargets).toEqual([
      'main-comments-chart',
      'main-followers-chart',
      'main-reactions-chart',
      'main-readers-chart',
    ]);

    brushCalls.forEach(([, opts]) => {
      expect(opts.xaxis.type).toBe('datetime');
      expect(opts.chart.selection.enabled).toBe(true);
    });

    expect(document.getElementById('brush-readers-chart')).not.toBeNull();
    expect(document.getElementById('brush-reactions-chart')).not.toBeNull();
    expect(document.getElementById('brush-comments-chart')).not.toBeNull();
    expect(document.getElementById('brush-followers-chart')).not.toBeNull();
  });

  test('brush selection defaults to last 90 days of data', async () => {
    initCharts({});
    await flushPromises();
    MockApexCharts.mockClear();

    document.getElementById('infinity-button').click();
    await flushPromises();

    const brushCalls = MockApexCharts.mock.calls.filter(
      ([, opts]) => opts.chart.brush && opts.chart.brush.enabled,
    );

    const labels = Object.keys(mockHistoricalData);
    const lastTimestamp = new Date(labels[labels.length - 1]).getTime();
    const ninetyDaysMs = 90 * 24 * 60 * 60 * 1000;
    const expectedMin = lastTimestamp - ninetyDaysMs;

    brushCalls.forEach(([, opts]) => {
      const { min, max } = opts.chart.selection.xaxis;
      expect(max).toBe(lastTimestamp);
      const firstTimestamp = new Date(labels[0]).getTime();
      expect(min).toBe(Math.max(firstTimestamp, expectedMin));
    });
  });

  test('infinity series data uses [timestamp, value] pairs', async () => {
    initCharts({});
    await flushPromises();
    MockApexCharts.mockClear();

    document.getElementById('infinity-button').click();
    await flushPromises();

    const mainCalls = MockApexCharts.mock.calls.filter(
      ([, opts]) => opts.chart.id && opts.chart.id.startsWith('main-'),
    );

    mainCalls.forEach(([, opts]) => {
      opts.series.forEach((s) => {
        s.data.forEach((point) => {
          expect(Array.isArray(point)).toBe(true);
          expect(point.length).toBe(2);
          expect(typeof point[0]).toBe('number');
          expect(typeof point[1]).toBe('number');
        });
      });
    });
  });

  test('switching from infinity back to week cleans up brush charts', async () => {
    initCharts({});
    await flushPromises();

    document.getElementById('infinity-button').click();
    await flushPromises();

    expect(document.getElementById('brush-readers-chart')).not.toBeNull();

    document.getElementById('week-button').click();
    await flushPromises();

    expect(document.getElementById('brush-readers-chart')).toBeNull();
    expect(document.getElementById('brush-reactions-chart')).toBeNull();
    expect(document.getElementById('brush-comments-chart')).toBeNull();
    expect(document.getElementById('brush-followers-chart')).toBeNull();
  });
});

describe('Analytics Dashboard – Bundled Endpoint Rendering', () => {
  const { callDashboardAPI } = require('../client');

  beforeEach(() => {
    setupDOM();
    MockApexCharts.mockClear();
    mockRender.mockClear();
    mockDestroy.mockClear();
    callDashboardAPI.mockReset();
  });

  test('issues exactly ONE dashboard API call per initCharts', async () => {
    callDashboardAPI.mockResolvedValue(bundle());

    initCharts({});
    await flushPromises();

    expect(callDashboardAPI).toHaveBeenCalledTimes(1);
  });

  test('renders cards, charts, referrers, top contributors, and followers from single response', async () => {
    callDashboardAPI.mockResolvedValue(bundle());

    initCharts({});
    await flushPromises();

    // Cards populated (no more loading placeholders)
    expect(document.getElementById('readers-card').innerHTML).not.toContain('analytics-loading');
    expect(document.getElementById('reactions-card').innerHTML).toContain('unique reactors');

    // Referrers rendered
    const referrersContainer = document.getElementById('referrers-container');
    expect(referrersContainer.innerHTML).toContain('google.com');

    // Top contributors rendered
    const topContribContainer = document.getElementById('top-contributors-container');
    expect(topContribContainer.innerHTML).toContain('alice');
    expect(topContribContainer.innerHTML).toContain('bob');
    expect(topContribContainer.innerHTML.indexOf('alice')).toBeLessThan(topContribContainer.innerHTML.indexOf('bob'));

    // Follower engagement rendered
    const followerCard = document.getElementById('followers-card');
    expect(followerCard.querySelector('.follower-engagement')).not.toBeNull();

    // Charts rendered
    const chartCalls = MockApexCharts.mock.calls.filter(([, opts]) => opts.chart.type !== 'donut');
    expect(chartCalls.length).toBeGreaterThan(0);
  });

  test('loading placeholders are shown before data arrives', async () => {
    let resolve;
    callDashboardAPI.mockReturnValue(new Promise((r) => { resolve = r; }));

    initCharts({});
    // Don't flush — promise stays pending

    expect(document.getElementById('readers-chart').querySelector('.analytics-loading')).not.toBeNull();
    expect(document.getElementById('reactions-chart').querySelector('.analytics-loading')).not.toBeNull();

    resolve(bundle());
    await flushPromises();

    expect(document.getElementById('readers-chart').querySelector('.analytics-loading')).toBeNull();
  });

  test('hides unavailable panels and offers a single retry on failure', async () => {
    callDashboardAPI.mockRejectedValue(new Error('boom'));
    initCharts({});
    await flushPromises();

    expect(document.querySelector('[data-analytics-error]').hidden).toBe(false);
    expect(document.querySelectorAll('[data-analytics-retry]')).toHaveLength(1);
    document.querySelectorAll('[data-analytics-panel]').forEach((panel) => {
      expect(panel.hidden).toBe(true);
      expect(panel.getAttribute('aria-busy')).toBe('false');
    });
  });

  test('renders referrer domains as text', async () => {
    const domain = '<b>first.example</b>';
    callDashboardAPI.mockResolvedValue(bundle({ referrers: { domains: [{ domain, count: 5 }] } }));
    initCharts({});
    await flushPromises();
    const table = document.getElementById('referrers-container');
    expect(table.textContent).toContain(domain);
    expect(table.querySelector('b')).toBeNull();
  });

  test('top contributors shows empty message when no data', async () => {
    callDashboardAPI.mockResolvedValue(bundle({ top_contributors: [] }));

    initCharts({});
    await flushPromises();

    const container = document.getElementById('top-contributors-container');
    expect(container.innerHTML).toContain('top_contributors_empty');
  });

  test('stale response is discarded after navigation', async () => {
    let resolveStale;
    callDashboardAPI
      .mockReturnValueOnce(new Promise((r) => { resolveStale = r; }))
      .mockResolvedValueOnce(bundle({ top_contributors: [] }));

    initCharts({});
    // Simulate navigation — second initCharts cancels the first request
    initCharts({});
    await flushPromises();

    // Resolve the first (stale) call after navigation — it must be ignored
    resolveStale(bundle());
    await flushPromises();

    const container = document.getElementById('top-contributors-container');
    expect(container.innerHTML).not.toContain('alice');
  });

  test('follower engagement ratio renders on followers card', async () => {
    callDashboardAPI.mockResolvedValue(bundle());

    initCharts({});
    await flushPromises();

    const card = document.getElementById('followers-card');
    const engagement = card.querySelector('.follower-engagement');
    expect(engagement).not.toBeNull();
    expect(engagement.textContent).toContain('follower_engagement_ratio');
  });

  test('follower engagement does not render when no followers', async () => {
    callDashboardAPI.mockResolvedValue(bundle({
      follower_engagement: { total_followers: 0, engaged_followers: 0, ratio: 0.0 },
    }));

    initCharts({});
    await flushPromises();

    const card = document.getElementById('followers-card');
    expect(card.querySelector('.follower-engagement')).toBeNull();
  });

  test('charts show empty state message when historical data is empty', async () => {
    callDashboardAPI.mockResolvedValue(bundle({
      historical: {},
      totals: {
        comments: { total: 0 },
        reactions: { total: 0, like: 0, readinglist: 0, unicorn: 0, exploding_head: 0, raised_hands: 0, fire: 0, unique_reactors: 0 },
        page_views: { total: 0, average_read_time_in_seconds: 0 },
        follows: { total: 0 },
      },
      referrers: { domains: [] },
    }));

    initCharts({});
    await flushPromises();

    ['readers-chart', 'reactions-chart', 'comments-chart', 'followers-chart'].forEach((id) => {
      const el = document.getElementById(id);
      expect(el.innerHTML).toContain('dashboard_analytics_no_data');
    });

    const mainChartCalls = MockApexCharts.mock.calls.filter(([, opts]) => opts.chart.type !== 'donut');
    expect(mainChartCalls.length).toBe(0);
  });

  test('referrers show empty state when no domains', async () => {
    callDashboardAPI.mockResolvedValue(bundle({ referrers: { domains: [] } }));

    initCharts({});
    await flushPromises();

    const container = document.getElementById('referrers-container');
    expect(container.innerHTML).toContain('dashboard_analytics_no_referrers');

    const donutCalls = MockApexCharts.mock.calls.filter(([, opts]) => opts.chart.type === 'donut');
    expect(donutCalls.length).toBe(0);
  });

  test('cards show zero values when data is empty', async () => {
    callDashboardAPI.mockResolvedValue(bundle({
      historical: {},
      totals: {
        comments: { total: 0 },
        reactions: { total: 0, like: 0, readinglist: 0, unicorn: 0, exploding_head: 0, raised_hands: 0, fire: 0, unique_reactors: 0 },
        page_views: { total: 0, average_read_time_in_seconds: 0 },
        follows: { total: 0 },
      },
      referrers: { domains: [] },
    }));

    initCharts({});
    await flushPromises();

    expect(document.getElementById('readers-card').innerHTML).toContain('0');
    expect(document.getElementById('reactions-card').innerHTML).toContain('0');
    expect(document.getElementById('comments-card').innerHTML).toContain('0');
  });

  test('renders Gems series in reactions chart and gem count badge in top contributors', async () => {
    const dayKey = Object.keys(mockHistoricalData)[0];
    const historicalWithGem = {
      [dayKey]: {
        comments: { total: 1 },
        reactions: {
          total: 7, like: 3, readinglist: 1, unicorn: 1,
          exploding_head: 0, raised_hands: 0, fire: 0, gem: 2,
        },
        page_views: { total: 40, average_read_time_in_seconds: 25 },
        follows: { total: 0 },
      },
    };
    const contributorsWithGem = [
      {
        user_id: 9,
        username: 'curator',
        name: 'Curator',
        profile_image: '/img/curator.png',
        gems_count: 2,
        reactions_count: 1,
        comments_count: 0,
        score: 17,
      },
    ];

    callDashboardAPI.mockResolvedValue(bundle({
      historical: historicalWithGem,
      top_contributors: contributorsWithGem,
    }));

    initCharts({});
    await flushPromises();

    // Total reactions card includes gems (total 7 - readinglist 1 = 6)
    expect(document.getElementById('reactions-card').innerHTML).toContain('>6<');

    const reactionsChartCall = MockApexCharts.mock.calls.find(
      ([el]) => el && el.id === 'reactions-chart',
    );
    expect(reactionsChartCall).toBeDefined();
    const seriesNames = reactionsChartCall[1].series.map((s) => s.name);
    expect(seriesNames).toEqual([
      'dashboard_analytics_series_total',
      'dashboard_analytics_series_likes',
      'dashboard_analytics_series_unicorns',
      'dashboard_analytics_series_exploding_heads',
      'dashboard_analytics_series_raised_hands',
      'dashboard_analytics_series_fire',
      'dashboard_analytics_series_gems',
      'dashboard_analytics_bookmarks',
    ]);
    const gemsSeries = reactionsChartCall[1].series.find(
      (s) => s.name === 'dashboard_analytics_series_gems',
    );
    expect(gemsSeries.data).toEqual([2]);

    const topContribContainer = document.getElementById('top-contributors-container');
    expect(topContribContainer.textContent).toContain('2 top_contributors_gems');
  });

  test('destroys leftover charts and returns cleanly when stats controls are absent', async () => {
    callDashboardAPI.mockResolvedValue(bundle());
    initCharts({ articleId: '10' });
    await flushPromises();
    expect(callDashboardAPI).toHaveBeenCalledTimes(1);

    mockDestroy.mockClear();
    callDashboardAPI.mockClear();

    // Simulate navigating to a never-published draft/scheduled stats page without chart controls
    document.body.innerHTML = '<a id="article" data-article-id="11">Draft Title</a>';

    expect(() => initCharts({ articleId: '11' })).not.toThrow();
    expect(mockDestroy).toHaveBeenCalled();
    expect(callDashboardAPI).not.toHaveBeenCalled();
  });
});

describe('Analytics Dashboard – Accessible Chart Data Tables', () => {
  const { callDashboardAPI } = require('../client');

  const sampleHistorical = {
    '2026-12-18': {
      comments: { total: 2 },
      reactions: {
        total: 10,
        like: 5,
        readinglist: 2,
        unicorn: 1,
        exploding_head: 0,
        raised_hands: 1,
        fire: 0,
        gem: 1,
      },
      page_views: { total: 1200, average_read_time_in_seconds: 42.4 },
      follows: { total: 3 },
    },
    '2026-12-19': {
      comments: { total: 0 },
      reactions: {
        total: 4,
        like: 3,
        readinglist: 1,
        unicorn: 0,
        exploding_head: 0,
        raised_hands: 0,
        fire: 0,
        gem: 0,
      },
      page_views: { total: 85, average_read_time_in_seconds: 15 },
      follows: { total: 2 },
    },
  };

  function mockApexWithSvg() {
    MockApexCharts.mockImplementation((el, opts) => ({
      render: jest.fn().mockImplementation(() => {
        if (opts?.chart?.toolbar?.show) {
          const toolbar = document.createElement('div');
          toolbar.className = 'apexcharts-toolbar';
          const iconSvg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
          iconSvg.setAttribute('aria-label', 'Zoom In');
          toolbar.appendChild(iconSvg);
          el.appendChild(toolbar);
        }
        const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
        svg.setAttribute('class', 'apexcharts-svg');
        svg.setAttribute('role', 'application');
        svg.setAttribute('aria-label', 'line chart with 2 data series');
        el.appendChild(svg);
        return Promise.resolve();
      }),
      destroy: mockDestroy,
    }));
  }

  beforeEach(() => {
    setupDOM();
    MockApexCharts.mockClear();
    mockRender.mockClear();
    mockDestroy.mockClear();
    mockApexWithSvg();
    callDashboardAPI.mockResolvedValue(bundle({ historical: sampleHistorical }));
  });

  afterEach(() => {
    destroyCharts();
    MockApexCharts.mockImplementation(() => ({
      render: mockRender,
      destroy: mockDestroy,
    }));
  });

  test('renders a collapsed accessible data table for all four charts with formatted values', async () => {
    initCharts({});
    await flushPromises();

    ['readers-chart', 'reactions-chart', 'comments-chart', 'followers-chart'].forEach((id) => {
      const details = document.querySelector(`details[data-chart-table-for="${id}"]`);
      expect(details).not.toBeNull();
      expect(details.open).toBe(false);

      const summary = details.querySelector('summary');
      expect(summary.id).toBe(`${id}-table-summary`);
      expect(summary.textContent).toContain('dashboard_analytics_view_as_table');

      const region = details.querySelector('[role="region"]');
      expect(region.tabIndex).toBe(0);
      expect(region.getAttribute('aria-labelledby')).toBe(`${id}-table-caption`);

      const caption = details.querySelector(`#${id}-table-caption`);
      expect(caption).not.toBeNull();
      expect(caption.textContent.trim().length).toBeGreaterThan(0);
    });

    const readersTable = document.getElementById('readers-chart-table');
    const readersHeaders = Array.from(readersTable.querySelectorAll('thead th')).map((th) => th.textContent);
    expect(readersHeaders).toEqual([
      'dashboard_analytics_date',
      'dashboard_analytics_series_reads',
      'dashboard_analytics_series_avg_read_time',
    ]);

    const reactionsTable = document.getElementById('reactions-chart-table');
    const reactionsHeaders = Array.from(
      reactionsTable.querySelectorAll('thead th'),
    ).map((th) => th.textContent);
    expect(reactionsHeaders).toEqual([
      'dashboard_analytics_date',
      'dashboard_analytics_series_total',
      'dashboard_analytics_series_likes',
      'dashboard_analytics_series_unicorns',
      'dashboard_analytics_series_exploding_heads',
      'dashboard_analytics_series_raised_hands',
      'dashboard_analytics_series_fire',
      'dashboard_analytics_series_gems',
      'dashboard_analytics_bookmarks',
    ]);

    const commentsHeaders = Array.from(
      document.querySelectorAll('#comments-chart-table thead th'),
    ).map((th) => th.textContent);
    expect(commentsHeaders).toEqual([
      'dashboard_analytics_date',
      'dashboard_analytics_comments',
    ]);

    const followersHeaders = Array.from(
      document.querySelectorAll('#followers-chart-table thead th'),
    ).map((th) => th.textContent);
    expect(followersHeaders).toEqual([
      'dashboard_analytics_date',
      'dashboard_analytics_series_total_followers',
    ]);

    const readersRows = Array.from(readersTable.querySelectorAll('tbody tr')).map((row) => [
      row.querySelector('th[scope="row"]').textContent,
      ...Array.from(row.querySelectorAll('td')).map((td) => td.textContent),
    ]);
    expect(readersRows).toEqual([
      ['2026-12-18', '1,200', '42s'],
      ['2026-12-19', '85', '15s'],
    ]);

    const reactionsFirstRow = Array.from(
      reactionsTable.querySelectorAll('tbody tr:first-child td'),
    ).map((td) => td.textContent);
    // Total excludes bookmarks (10 - 2 = 8); Gems (1) and Bookmarks (2) are both represented
    expect(reactionsFirstRow).toEqual(['8', '5', '1', '0', '1', '0', '1', '2']);

    const followersTable = document.getElementById('followers-chart-table');
    const followersRows = Array.from(followersTable.querySelectorAll('tbody tr td')).map(
      (td) => td.textContent,
    );
    // Cumulative followers: 3 then 3 + 2 = 5
    expect(followersRows).toEqual(['3', '5']);
  });

  test('replaces generic ApexCharts aria-label and links svg via aria-describedby', async () => {
    initCharts({});
    await flushPromises();

    const readersSvg = document.querySelector('#readers-chart svg.apexcharts-svg');
    expect(readersSvg.getAttribute('aria-label')).toBe(
      'dashboard_analytics_readers chart from 2026-12-18 to 2026-12-19',
    );
    expect(readersSvg.getAttribute('aria-describedby')).toBe('readers-chart-table-summary');

    const mainCalls = MockApexCharts.mock.calls.filter(
      ([, opts]) => opts.chart.type !== 'donut',
    );
    expect(mainCalls).toHaveLength(4);
    mainCalls.forEach(([, opts]) => {
      expect(opts.chart.redrawOnParentResize).toBe(false);
    });
    const readersCall = mainCalls.find(([el]) => el.id === 'readers-chart');
    expect(readersCall[1].chart.accessibility).toEqual({
      description: 'dashboard_analytics_readers chart from 2026-12-18 to 2026-12-19',
    });

    const commentsSvg = document.querySelector('#comments-chart svg.apexcharts-svg');
    expect(commentsSvg.getAttribute('aria-label')).toBe(
      'dashboard_analytics_comments chart from 2026-12-18 to 2026-12-19',
    );
    expect(commentsSvg.getAttribute('aria-describedby')).toBe('comments-chart-table-summary');
  });

  test('uses singular date aria-label when historical data has a single day', async () => {
    callDashboardAPI.mockResolvedValue(
      bundle({ historical: { '2026-12-18': sampleHistorical['2026-12-18'] } }),
    );

    initCharts({});
    await flushPromises();

    const readersSvg = document.querySelector('#readers-chart svg');
    expect(readersSvg.getAttribute('aria-label')).toBe(
      'dashboard_analytics_readers chart for 2026-12-18',
    );
  });

  test('escapes date labels using textContent without injecting HTML', async () => {
    const label = '<img src=x onerror=alert(1)>';
    callDashboardAPI.mockResolvedValue(
      bundle({ historical: { [label]: sampleHistorical['2026-12-18'] } }),
    );

    initCharts({});
    await flushPromises();

    const dateCell = document.querySelector('#readers-chart-table tbody th[scope="row"]');
    expect(dateCell.textContent).toBe(label);
    expect(dateCell.querySelector('img')).toBeNull();
  });

  test('places data table after brush chart in infinity mode and labels the brush svg', async () => {
    initCharts({});
    await flushPromises();

    document.getElementById('infinity-button').click();
    await flushPromises();

    const readersChart = document.getElementById('readers-chart');
    const brush = document.getElementById('brush-readers-chart');
    const details = document.querySelector('details[data-chart-table-for="readers-chart"]');

    expect(readersChart.nextElementSibling).toBe(brush);
    expect(brush.nextElementSibling).toBe(details);
    expect(readersChart.querySelector('.apexcharts-toolbar svg').getAttribute('aria-label')).toBe(
      'Zoom In',
    );
    expect(readersChart.querySelector('svg.apexcharts-svg').getAttribute('aria-label')).toBe(
      'dashboard_analytics_readers chart from 2026-12-18 to 2026-12-19',
    );
    expect(brush.querySelector('svg.apexcharts-svg').getAttribute('aria-label')).toBe(
      'dashboard_analytics_readers date range selector',
    );

    const brushCalls = MockApexCharts.mock.calls.filter(
      ([, opts]) => opts.chart.brush && opts.chart.brush.enabled,
    );
    expect(brushCalls).toHaveLength(4);
    brushCalls.forEach(([, opts]) => {
      expect(opts.chart.redrawOnParentResize).toBe(false);
    });
    const readersBrushCall = brushCalls.find(
      ([el]) => el && el.id === 'brush-readers-chart',
    );
    expect(readersBrushCall[1].chart.accessibility).toEqual({
      description: 'dashboard_analytics_readers date range selector',
    });

    // Switching back to week removes brush and replaces table without duplicating
    document.getElementById('week-button').click();
    await flushPromises();

    expect(document.querySelectorAll('details[data-chart-table-for="readers-chart"]')).toHaveLength(1);
    expect(document.getElementById('brush-readers-chart')).toBeNull();
  });

  test('removes chart data tables on empty data and destroyCharts', async () => {
    initCharts({});
    await flushPromises();
    expect(document.querySelectorAll('details[data-chart-table-for]')).toHaveLength(4);

    callDashboardAPI.mockResolvedValue(bundle({ historical: {} }));
    document.getElementById('month-button').click();
    await flushPromises();
    expect(document.querySelectorAll('details[data-chart-table-for]')).toHaveLength(0);

    callDashboardAPI.mockResolvedValue(bundle({ historical: sampleHistorical }));
    document.getElementById('week-button').click();
    await flushPromises();
    expect(document.querySelectorAll('details[data-chart-table-for]')).toHaveLength(4);

    destroyCharts();
    expect(document.querySelectorAll('details[data-chart-table-for]')).toHaveLength(0);
  });

  test('restores svg accessibility attributes after ApexCharts redraws without duplicating tables', async () => {
    initCharts({});
    await flushPromises();
    MockApexCharts.mockClear();

    document.getElementById('infinity-button').click();
    await flushPromises();

    const mainCall = MockApexCharts.mock.calls.find(
      ([el]) => el && el.id === 'readers-chart',
    );
    const brushCall = MockApexCharts.mock.calls.find(
      ([el]) => el && el.id === 'brush-readers-chart',
    );
    const [mainEl, mainOpts] = mainCall;
    const [brushEl, brushOpts] = brushCall;

    // Simulate ApexCharts recreating the SVG DOM on resize/update
    mainEl.replaceChildren();
    const replacedMainSvg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
    replacedMainSvg.setAttribute('class', 'apexcharts-svg');
    replacedMainSvg.setAttribute('aria-label', 'line chart with 2 data series');
    mainEl.appendChild(replacedMainSvg);
    mainOpts.chart.events.updated();

    expect(replacedMainSvg.getAttribute('aria-label')).toBe(
      'dashboard_analytics_readers chart from 2026-12-18 to 2026-12-19',
    );
    expect(replacedMainSvg.getAttribute('aria-describedby')).toBe(
      'readers-chart-table-summary',
    );
    expect(
      document.querySelectorAll('details[data-chart-table-for="readers-chart"]'),
    ).toHaveLength(1);

    brushEl.replaceChildren();
    const replacedBrushSvg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
    replacedBrushSvg.setAttribute('class', 'apexcharts-svg');
    replacedBrushSvg.setAttribute('aria-label', 'area chart with 1 data series');
    brushEl.appendChild(replacedBrushSvg);
    brushOpts.chart.events.updated();

    expect(replacedBrushSvg.getAttribute('aria-label')).toBe(
      'dashboard_analytics_readers date range selector',
    );

    // Toolbar icon SVGs remain untouched if svg.apexcharts-svg is momentarily absent
    mainEl.replaceChildren();
    const toolbar = document.createElement('div');
    toolbar.className = 'apexcharts-toolbar';
    const toolbarIcon = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
    toolbarIcon.setAttribute('aria-label', 'Zoom In');
    toolbar.appendChild(toolbarIcon);
    mainEl.appendChild(toolbar);
    mainOpts.chart.events.updated();
    expect(toolbarIcon.getAttribute('aria-label')).toBe('Zoom In');
    expect(toolbarIcon.getAttribute('aria-describedby')).toBeNull();

    destroyCharts();
    mainEl.replaceChildren();
    const staleSvg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
    staleSvg.setAttribute('class', 'apexcharts-svg');
    staleSvg.setAttribute('aria-label', 'line chart with 2 data series');
    mainEl.appendChild(staleSvg);
    mainOpts.chart.events.updated();
    expect(staleSvg.getAttribute('aria-describedby')).toBeNull();
  });

  test('applies tooltip value formatter on article stats pages without .dashboard-analytics', async () => {
    initCharts({ articleId: 42 });
    await flushPromises();

    const readersCall = MockApexCharts.mock.calls.find(
      ([el]) => el && el.id === 'readers-chart',
    );
    const [, opts] = readersCall;
    expect(opts.tooltip.y.formatter(1200, { seriesIndex: 0 })).toBe('1,200');
    expect(opts.tooltip.y.formatter(42.4, { seriesIndex: 1 })).toBe('42s');
  });
});
