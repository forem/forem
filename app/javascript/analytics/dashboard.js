import { createLoader } from '../dashboard/loader';
import { listenUntilAbort, mountDashboard } from '../dashboard/mount';
import { dashboardNumber, setDashboardNumber, setDashboardText } from '../dashboard/numbers';
import { callDashboardAPI } from './client';
import { locale } from '@utilities/locale';
import { loadApexCharts } from '@utilities/apexChartsLoader';

const activeCharts = new Map();
let controls;

function isDarkMode() {
  return document.body.classList.contains('dark-theme');
}

function resetActive(activeButton) {
  const buttons = document.querySelectorAll(
    '.crayons-tabs--analytics .crayons-tabs__item',
  );
  for (let i = 0; i < buttons.length; i += 1) {
    const button = buttons[i];
    button.classList.remove('crayons-tabs__item--current');
    button.removeAttribute('aria-current');
  }

  activeButton.classList.add('crayons-tabs__item--current');
  activeButton.setAttribute('aria-current', 'page');
}

function sumAnalytics(data, key) {
  return Object.entries(data).reduce((sum, day) => sum + day[1][key].total, 0);
}

function sumBookmarks(data) {
  return Object.entries(data).reduce(
    (sum, day) => sum + (day[1].reactions.readinglist || 0),
    0,
  );
}

function writeCard(id, header, value, caption) {
  const card = document.getElementById(id);
  const label = document.createElement('div');
  label.className = 'summary-stats__label';
  label.textContent = header;
  const stat = document.createElement('div');
  stat.className = 'featured-stat';
  if (card.closest('.dashboard-analytics')) {
    setDashboardNumber(stat, value, 1_000_000);
  } else {
    stat.textContent = dashboardNumber(value);
  }
  card.replaceChildren(label, stat);

  if (caption) {
    const note = document.createElement('p');
    note.className = 'color-base-60 fs-s';
    note.textContent = caption;
    card.appendChild(note);
  }
}

function writeCards(data, timeRangeLabel, totals) {
  const header = (key) => [locale(key), timeRangeLabel].filter(Boolean).join(' ');
  const bookmarks = sumBookmarks(data);
  const reactions = sumAnalytics(data, 'reactions') - bookmarks;
  const uniqueReactors = totals?.reactions?.unique_reactors || 0;
  const avgReadTime = totals?.page_views?.average_read_time_in_seconds || 0;

  writeCard(
    'readers-card',
    header('core.dashboard_analytics_readers'),
    sumAnalytics(data, 'page_views'),
    avgReadTime > 0 && locale('core.dashboard_analytics_avg_read_time', { seconds: avgReadTime }),
  );
  writeCard(
    'reactions-card',
    header('core.dashboard_analytics_reactions'),
    reactions,
    locale('core.dashboard_analytics_unique_reactors', { count: uniqueReactors }),
  );
  writeCard('comments-card', header('core.dashboard_analytics_comments'), sumAnalytics(data, 'comments'));
  writeCard('bookmarks-card', header('core.dashboard_analytics_bookmarks'), bookmarks);
  if (document.getElementById('followers-card')) {
    writeCard('followers-card', header('core.dashboard_analytics_followers'), sumAnalytics(data, 'follows'));
  }
}

async function renderChart(ApexCharts, signal, { id, chartType = 'line', showPoints = true, labels, series, colors, strokeDashArray, fillOptions, dataLabels, yaxis, isInfinity = false }) {
  const brushId = `brush-${id}`;
  const mainChartId = `main-${id}`;

  // Convert labels to timestamps for infinity mode (enables datetime x-axis + brush)
  const timestamps = isInfinity ? labels.map((l) => new Date(l).getTime()) : null;

  // Calculate 90-day selection window for infinity mode (used by both main chart and brush)
  let selMin, selMax;
  if (isInfinity && timestamps && timestamps.length > 0) {
    const ninetyDaysMs = 90 * 24 * 60 * 60 * 1000;
    selMin = Math.max(timestamps[0], timestamps[timestamps.length - 1] - ninetyDaysMs);
    selMax = timestamps[timestamps.length - 1];
  }

  // X-axis: datetime for infinity (brush support), categories for week/month
  const xaxisConfig = isInfinity
    ? {
        type: 'datetime',
        min: selMin,
        max: selMax,
        labels: { datetimeUTC: false, style: { fontSize: '11px' } },
      }
    : {
        categories: labels,
        labels: {
          rotate: -45,
          rotateAlways: false,
          hideOverlappingLabels: true,
          style: { fontSize: '11px' },
        },
        tickAmount: Math.min(labels.length, 14),
      };

  // For infinity, pair values with timestamps: [[ts, val], ...]
  const chartSeries = isInfinity
    ? series.map((s) => ({ ...s, data: s.data.map((val, i) => [timestamps[i], val]) }))
    : series;

  const options = {
    chart: {
      ...(isInfinity ? { id: mainChartId } : {}),
      type: chartType,
      height: 320,
      toolbar: { show: isInfinity, autoSelected: 'zoom' },
      zoom: { enabled: isInfinity },
      animations: {
        enabled: !window.matchMedia?.('(prefers-reduced-motion: reduce)').matches,
        easing: 'easeinout',
        speed: 400,
      },
    },
    series: chartSeries,
    colors,
    xaxis: xaxisConfig,
    yaxis: yaxis || {
      min: 0,
      labels: {
        formatter: (val) => Math.round(val),
      },
    },
    stroke: {
      curve: 'smooth',
      width: 2,
      dashArray: strokeDashArray || Array(series.length).fill(0),
    },
    markers: {
      size: showPoints ? 3 : 0,
    },
    legend: {
      position: 'top',
    },
    theme: {
      mode: isDarkMode() ? 'dark' : 'light',
    },
    tooltip: {
      shared: true,
      intersect: false,
    },
    grid: {
      borderColor: isDarkMode() ? '#333' : '#e7e7e7',
    },
  };

  if (fillOptions) {
    options.fill = fillOptions;
  }

  if (dataLabels) {
    options.dataLabels = dataLabels;
  }

  const el = document.getElementById(id);
  if (!el) return;

  // Keep room for the plot on narrow screens. The second readers axis
  // measures time, and the tooltip still exposes each exact data point.
  if (el.closest('.dashboard-analytics')) {
    const counts = Array.isArray(options.yaxis) ? options.yaxis[0] : options.yaxis;
    counts.labels.formatter = (value) => dashboardNumber(Math.round(value), 10_000);
    options.tooltip.y = {
      formatter(value, { seriesIndex }) {
        if (value == null) return '';
        const seconds = id === 'readers-chart' && seriesIndex === 1;
        return seconds ? `${Math.round(value)}s` : dashboardNumber(value);
      },
    };
  }

  el.replaceChildren();
  const chart = new ApexCharts(el, options);
  activeCharts.set(el, chart);
  // Brushes can only bind after the main chart is in the Apex registry.
  await chart.render();
  if (signal.aborted || !el.isConnected || !timestamps?.length) return;

  const brushEl = document.createElement('div');
  brushEl.id = brushId;
  el.parentNode.insertBefore(brushEl, el.nextSibling);

  const brushOptions = {
    chart: {
      type: 'area',
      height: 100,
      brush: {
        target: mainChartId,
        enabled: true,
      },
      selection: {
        enabled: true,
        xaxis: { min: selMin, max: selMax },
      },
      toolbar: { show: false },
      animations: { enabled: false },
    },
    series: [{ name: chartSeries[0].name, data: chartSeries[0].data }],
    colors: [colors[0]],
    xaxis: {
      type: 'datetime',
      labels: { datetimeUTC: false, style: { fontSize: '10px' } },
      axisBorder: { show: false },
    },
    yaxis: {
      min: 0,
      labels: { show: false },
    },
    fill: {
      type: 'gradient',
      gradient: { opacityFrom: 0.3, opacityTo: 0.05 },
    },
    stroke: { width: 1, curve: 'smooth' },
    legend: { show: false },
    dataLabels: { enabled: false },
    theme: {
      mode: isDarkMode() ? 'dark' : 'light',
    },
    grid: {
      borderColor: isDarkMode() ? '#333' : '#e7e7e7',
      padding: { left: 10, right: 10 },
    },
  };

  const brushChart = new ApexCharts(brushEl, brushOptions);
  activeCharts.set(brushEl, brushChart);
  await brushChart.render();
}

function drawCharts(ApexCharts, signal, data, isInfinity) {
  const labels = Object.keys(data);

  if (labels.length === 0) {
    ['reactions-chart', 'comments-chart', 'readers-chart', 'followers-chart'].forEach((id) => {
      const el = document.getElementById(id);
      if (el) {
        el.innerHTML = `<p class="color-base-60 fs-s m-5 text-center">${locale('core.dashboard_analytics_no_data')}</p>`;
      }
    });
    return;
  }

  const parsedData = Object.entries(data).map((date) => date[1]);
  const comments = parsedData.map((date) => date.comments.total);
  const reactions = parsedData.map((date) => date.reactions.total);
  const likes = parsedData.map((date) => date.reactions.like);
  const readingList = parsedData.map((date) => date.reactions.readinglist);
  const unicorns = parsedData.map((date) => date.reactions.unicorn);
  const explodingHeads = parsedData.map((date) => date.reactions.exploding_head);
  const raisedHands = parsedData.map((date) => date.reactions.raised_hands);
  const fires = parsedData.map((date) => date.reactions.fire);
  const gems = parsedData.map((date) => date.reactions.gem || 0);
  // Total excluding bookmarks — bookmarks are shown separately; Gems are included in Total
  const reactionsExclBookmarks = reactions.map((val, i) => val - readingList[i]);
  const readers = parsedData.map((date) => date.page_views.total);
  const avgReadTime = parsedData.map((date) => date.page_views.average_read_time_in_seconds || 0);
  const followers = parsedData.map((date) => date.follows.total);
  // Cumulative running total for follower growth
  const cumulativeFollowers = followers.reduce((acc, val) => {
    acc.push((acc.length ? acc[acc.length - 1] : 0) + val);
    return acc;
  }, []);

  // Infinity mode: brush navigator + datetime x-axis
  const charts = [];
  // When timeRange is "Infinity" we hide the points to avoid over-crowding the UI
  const showPoints = !isInfinity;

  charts.push({
    id: 'reactions-chart',
    showPoints,
    labels,
    isInfinity,
    colors: ['#4bc0c0', '#e56464', '#9d39e9', '#f59e0b', '#10b981', '#ef4444', '#ec4899', '#0a85ff'],
    // dashArray: 0 = solid for first 7 series (including Gems), 5 = dashed for Bookmarks (last)
    strokeDashArray: [0, 0, 0, 0, 0, 0, 0, 5],
    series: [
      { name: 'Total', data: reactionsExclBookmarks },
      { name: 'Likes', data: likes },
      { name: 'Unicorns', data: unicorns },
      { name: 'Exploding Heads', data: explodingHeads },
      { name: 'Raised Hands', data: raisedHands },
      { name: 'Fire', data: fires },
      { name: 'Gems', data: gems },
      { name: 'Bookmarks', data: readingList },
    ],
  });

  charts.push({
    id: 'comments-chart',
    showPoints,
    labels,
    isInfinity,
    colors: ['#4bc0c0'],
    series: [{ name: 'Comments', data: comments }],
  });

  charts.push({
    id: 'readers-chart',
    showPoints,
    labels,
    isInfinity,
    colors: ['#9d39e9', '#10b981'],
    strokeDashArray: [0, 4],
    series: [
      { name: 'Reads', data: readers },
      { name: 'Avg Read Time (s)', data: avgReadTime },
    ],
    yaxis: [
      {
        min: 0,
        title: { text: 'Reads', style: { color: '#9d39e9', fontSize: '12px' } },
        labels: { formatter: (val) => Math.round(val) },
      },
      {
        opposite: true,
        min: 0,
        title: { text: 'Avg Read Time (s)', style: { color: '#10b981', fontSize: '12px' } },
        labels: { formatter: (val) => `${Math.round(val)}s` },
      },
    ],
  });

  charts.push({
    id: 'followers-chart',
    chartType: 'area',
    showPoints: false,
    labels,
    isInfinity,
    colors: ['#f59e0b'],
    series: [{ name: 'Total Followers', data: cumulativeFollowers }],
    fillOptions: {
      type: 'gradient',
      gradient: {
        shadeIntensity: 1,
        opacityFrom: 0.4,
        opacityTo: 0.05,
        stops: [0, 95, 100],
      },
    },
    dataLabels: {
      enabled: true,
      formatter: (val, { dataPointIndex }) => {
        // Show label only when the cumulative total increased (new followers gained)
        const previous = cumulativeFollowers[dataPointIndex - 1] || 0;
        return val !== previous ? dashboardNumber(val, 10_000) : '';
      },
      offsetY: -8,
      style: {
        fontSize: '11px',
        fontWeight: 600,
        colors: ['#f59e0b'],
      },
      background: {
        enabled: true,
        foreColor: '#fff',
        borderRadius: 3,
        padding: 4,
        borderWidth: 0,
        dropShadow: { enabled: false },
      },
    },
  });
  return Promise.all(charts.map((options) => renderChart(ApexCharts, signal, options)));
}

function drawReferrerChart(ApexCharts, data) {
  const MAX_SLICES = 8;
  const referrers = data.domains
    .map((r) => ({ label: r.domain?.replace(/[<>]/g, '') || 'Other', count: r.count }))
    .sort((a, b) => b.count - a.count);

  if (referrers.length === 0) return;

  let labels, series;
  if (referrers.length <= MAX_SLICES) {
    labels = referrers.map((r) => r.label);
    series = referrers.map((r) => r.count);
  } else {
    const top = referrers.slice(0, MAX_SLICES - 1);
    const rest = referrers.slice(MAX_SLICES - 1);
    const otherCount = rest.reduce((sum, r) => sum + r.count, 0);
    labels = [...top.map((r) => r.label), 'Other'];
    series = [...top.map((r) => r.count), otherCount];
  }

  const options = {
    chart: {
      type: 'donut',
      height: 300,
      animations: {
        enabled: !window.matchMedia?.('(prefers-reduced-motion: reduce)').matches,
        easing: 'easeinout',
        speed: 400,
      },
    },
    theme: {
      mode: isDarkMode() ? 'dark' : 'light',
    },
    series,
    labels,
    legend: {
      position: 'bottom',
      fontSize: '13px',
    },
    tooltip: {
      y: {
        formatter: (val) => `${val} views`,
      },
    },
    dataLabels: {
      enabled: false,
    },
    plotOptions: {
      pie: {
        donut: {
          size: '55%',
        },
      },
    },
  };

  const el = document.getElementById('referrers-chart');
  if (!el) return;
  el.replaceChildren();
  const chart = new ApexCharts(el, options);
  activeCharts.set(el, chart);
  return chart.render();
}

function renderReferrers(ApexCharts, data) {
  const container = document.getElementById('referrers-container');

  if (!data.domains || data.domains.length === 0) {
    container.innerHTML = `<tr><td colspan="2" class="analytics-empty color-base-60 fs-s p-4 text-center">${locale('core.dashboard_analytics_no_referrers')}</td></tr>`;
    const chartEl = document.getElementById('referrers-chart');
    if (chartEl) chartEl.innerHTML = '';
    return;
  }

  container.replaceChildren();
  const sorted = data.domains.filter(({ domain }) => domain);
  const direct = data.domains.find(({ domain }) => !domain);
  if (direct) sorted.push(direct);
  sorted.forEach(({ domain, count }) => {
    const row = container.insertRow();
    const source = row.insertCell();
    source.className = 'align-left';
    source.textContent = domain || 'Direct / Unknown';
    const views = row.insertCell();
    views.className = 'align-right';
    if (container.closest('.dashboard-analytics')) setDashboardNumber(views, count, 1_000_000);
    else views.textContent = count;
  });
  return drawReferrerChart(ApexCharts, data);
}

function renderTopContributors(data) {
  const container = document.getElementById('top-contributors-container');
  if (!container) return;

  container.innerHTML = '';

  if (!data || data.length === 0) {
    const emptyMsg = document.createElement('p');
    emptyMsg.className = 'analytics-empty color-base-60 fs-s p-4';
    emptyMsg.textContent = locale('core.top_contributors_empty');
    container.appendChild(emptyMsg);
    return;
  }

  const note = document.createElement('p');
  note.className = 'fs-xs color-base-50 mt-0 mb-3';
  note.style.fontStyle = 'italic';
  note.textContent = locale('core.top_contributors_weight_note');
  container.appendChild(note);

  data.forEach((contributor, index) => {
    const row = document.createElement('div');
    row.className = `flex items-center gap-3 py-3${index > 0 ? ' border-t-1 border-base-10' : ''}`;

    const rank = document.createElement('span');
    rank.className = 'color-base-50 fs-s fw-bold';
    rank.style.minWidth = '1.75rem';
    rank.style.textAlign = 'right';
    rank.textContent = index + 1;
    row.appendChild(rank);

    const avatar = document.createElement('img');
    avatar.className = 'crayons-avatar crayons-avatar--l';
    avatar.src = contributor.profile_image;
    avatar.alt = contributor.username;
    avatar.width = 40;
    avatar.height = 40;
    avatar.loading = 'lazy';
    row.appendChild(avatar);

    const info = document.createElement('div');
    info.className = 'flex-1 min-w-0';

    const nameLink = document.createElement('a');
    nameLink.href = `/${contributor.username}`;
    nameLink.className = 'fw-bold fs-base block truncate color-base-90';
    nameLink.textContent = contributor.name || contributor.username;
    nameLink.title = nameLink.textContent;
    info.appendChild(nameLink);

    const counts = document.createElement('div');
    counts.className = 'flex items-center gap-3 mt-1';
    if (container.closest('.dashboard-analytics')) counts.classList.add('flex-wrap');

    if (contributor.gems_count > 0) {
      const gSpan = document.createElement('span');
      gSpan.className = 'fs-s color-base-70';
      const gIcon = document.createElement('span');
      gIcon.style.color = '#ec4899';
      gIcon.textContent = '\uD83D\uDC8E';
      const gStrong = document.createElement('strong');
      setDashboardNumber(gStrong, contributor.gems_count, 100_000);
      gSpan.appendChild(gIcon);
      gSpan.append(' ', gStrong, ' ', locale('core.top_contributors_gems'));
      counts.appendChild(gSpan);
    }

    if (contributor.reactions_count > 0) {
      const rSpan = document.createElement('span');
      rSpan.className = 'fs-s color-base-70';
      const rIcon = document.createElement('span');
      rIcon.style.color = '#4bc0c0';
      rIcon.textContent = '\u2764\uFE0F';
      const rStrong = document.createElement('strong');
      setDashboardNumber(rStrong, contributor.reactions_count, 100_000);
      rSpan.appendChild(rIcon);
      rSpan.append(' ', rStrong, ' ', locale('core.top_contributors_reactions'));
      counts.appendChild(rSpan);
    }

    if (contributor.comments_count > 0) {
      const cSpan = document.createElement('span');
      cSpan.className = 'fs-s color-base-70';
      const cIcon = document.createElement('span');
      cIcon.style.color = '#9d39e9';
      cIcon.textContent = '\uD83D\uDCAC';
      const cStrong = document.createElement('strong');
      setDashboardNumber(cStrong, contributor.comments_count, 100_000);
      cSpan.appendChild(cIcon);
      cSpan.append(' ', cStrong, ' ', locale('core.top_contributors_comments'));
      counts.appendChild(cSpan);
    }

    info.appendChild(counts);
    row.appendChild(info);
    container.appendChild(row);
  });
}

function renderFollowerEngagement(data) {
  const card = document.getElementById('followers-card');
  if (!card) return;

  // Remove any previous engagement line
  const existing = card.querySelector('.follower-engagement');
  if (existing) existing.remove();

  if (!data || data.total_followers === 0) return;

  const p = document.createElement('p');
  p.className = 'follower-engagement color-base-60 fs-s';
  p.appendChild(document.createTextNode(locale('core.follower_engagement_ratio', { ratio: data.ratio })));
  p.appendChild(document.createElement('br'));
  const detail = document.createElement('span');
  const format = (threshold) => locale('core.follower_engagement_detail', {
    engaged: dashboardNumber(data.engaged_followers, threshold),
    total: dashboardNumber(data.total_followers, threshold),
  });
  setDashboardText(detail, format(10_000), format());
  p.appendChild(detail);
  card.appendChild(p);
}

function showLoadingPlaceholders() {
  const cardIds = ['readers-card', 'reactions-card', 'comments-card', 'bookmarks-card', 'followers-card'];
  cardIds.forEach((id) => {
    const el = document.getElementById(id);
    if (el && !el.querySelector('.analytics-loading')) {
      el.innerHTML = '<div class="analytics-loading crayons-scaffold-loading w-75 h-0 py-4 mx-auto my-3"></div>';
    }
  });

  const chartIds = ['readers-chart', 'reactions-chart', 'comments-chart', 'followers-chart', 'referrers-chart'];
  chartIds.forEach((id) => {
    const el = document.getElementById(id);
    if (el && !el.querySelector('.analytics-loading')) {
      el.innerHTML = '<div class="analytics-loading crayons-scaffold-loading w-100 mx-auto" style="height:200px"></div>';
    }
  });

  document.getElementById('referrers-container')?.replaceChildren();
  const contributors = document.getElementById('top-contributors-container');
  if (contributors) {
    contributors.innerHTML = '<div class="analytics-loading crayons-scaffold-loading w-100 mx-auto" style="height:150px"></div>';
  }
}

function clearCharts() {
  // Dispose brushes before the charts they reference. Retain the actual DOM
  // nodes so cleanup also works after InstantClick has swapped the page.
  Array.from(activeCharts.entries()).reverse().forEach(([el, chart]) => {
    chart.destroy();
    if (el.id.startsWith('brush-')) el.remove();
  });
  activeCharts.clear();
}

function startDate(button, floor) {
  const date = new Date();
  if (button.id === 'infinity-button') return new Date(floor || '2019-04-01');
  if (button.id === 'month-button') date.setMonth(date.getMonth() - 1);
  else date.setDate(date.getDate() - 7);
  return date;
}

export function destroyCharts() {
  controls?.abort();
  clearCharts();
}

export function initCharts(context) {
  destroyCharts();
  const buttons = Array.from(document.querySelectorAll('.crayons-tabs--analytics button'));
  if (!buttons.length) return;
  const error = document.querySelector('[data-analytics-error]');
  const panels = document.querySelectorAll('[data-analytics-panel]');
  const dashboard = error.closest('.dashboard-analytics');
  let selected;
  let floor;
  controls = new AbortController();
  const lifetime = controls.signal;

  const load = createLoader(lifetime, {
    timeout: 30000,
    setLoading(loading) {
      panels.forEach((panel) => {
        panel.setAttribute('aria-busy', loading);
        if (loading) panel.hidden = false;
      });
      if (loading) {
        dashboard?.style.removeProperty('--retry-height');
        error.hidden = true;
        clearCharts();
        showLoadingPlaceholders();
      }
    },
    onError() {
      // Removing all charts at once can scroll a reader back several screens.
      // Retain only the portion above the bottom of the viewport. The sticky
      // notice keeps retry within reach, even at the end of a long dashboard.
      if (dashboard) {
        const { top, height } = dashboard.getBoundingClientRect();
        const visible = Math.min(height, Math.max(0, window.innerHeight - top));
        dashboard.style.setProperty('--retry-height', `${visible}px`);
      }
      clearCharts();
      panels.forEach((panel) => { panel.hidden = true; });
      error.hidden = false;
    },
    async load(signal, button) {
      // One bundled API call per period. Load the shared chart runtime in
      // parallel, without splitting the panels into separately throttled GETs.
      const [data, ApexCharts] = await Promise.all([
        callDashboardAPI(startDate(button, floor), context, signal),
        loadApexCharts(),
      ]);
      if (signal.aborted || !button.isConnected) return;
      if (data.start_date_floor) floor = data.start_date_floor;
      writeCards(data.historical, context.articleId ? button.dataset.period || '' : '', data.totals);
      renderTopContributors(data.top_contributors);
      renderFollowerEngagement(data.follower_engagement);
      await Promise.all([
        drawCharts(ApexCharts, signal, data.historical, button.id === 'infinity-button'),
        renderReferrers(ApexCharts, data.referrers),
      ]);
    },
  });

  function select(button) {
    if (button === selected && error.hidden) return;
    selected = button;
    resetActive(button);
    load(button);
  }

  buttons.forEach((button) => {
    listenUntilAbort(lifetime, button, 'click', () => select(button));
  });
  listenUntilAbort(lifetime, error.querySelector('[data-analytics-retry]'), 'click', () => {
    selected.focus({ preventScroll: true });
    load(selected);
  });
  select(buttons.find((button) => button.hasAttribute('aria-current')) || buttons[0]);
}

export function getActiveOrganizationId() {
  return document.querySelector('.analytics-nav a[aria-current="page"]')?.dataset.organizationId || null;
}

// Both entry points use the same mount, including restores from a post's
// stats to an organization dashboard (and vice versa). Read context afresh.
export function mountAnalytics() {
  mountDashboard('[data-analytics-controls]', (_, lifetime) => {
    const article = document.getElementById('article');
    if (article) {
      const { articleId, organizationId } = article.dataset;
      initCharts({ articleId, organizationId });
    } else {
      initCharts({ organizationId: getActiveOrganizationId() });
    }
    lifetime.addEventListener('abort', destroyCharts, { once: true });
  });
}
