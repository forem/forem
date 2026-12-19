import {
  loadApexCharts,
  resetApexChartsLoaderForTests,
} from '../apexChartsLoader';

describe('apexChartsLoader', () => {
  beforeEach(() => {
    resetApexChartsLoaderForTests();
    document.head.innerHTML = '';
    document.body.innerHTML = '';
    delete window.Forem;
  });

  afterEach(() => {
    document.head.innerHTML = '';
    document.body.innerHTML = '';
    delete window.Forem;
  });

  it('loads the fingerprinted runtime from the head meta tag and deduplicates concurrent callers', async () => {
    document.head.innerHTML =
      '<meta name="apexcharts-runtime-script" content="/assets/apexChartsRuntime-abc123.js">';

    const p1 = loadApexCharts();
    const p2 = loadApexCharts();

    const scripts = document.querySelectorAll(
      'script[data-apex-charts-runtime-bundle="true"]',
    );
    expect(scripts).toHaveLength(1);
    expect(scripts[0].getAttribute('src')).toBe(
      '/assets/apexChartsRuntime-abc123.js',
    );

    const FakeApexCharts = jest.fn();
    window.Forem = { ApexCharts: FakeApexCharts };
    scripts[0].dispatchEvent(new Event('load'));

    await expect(p1).resolves.toBe(FakeApexCharts);
    await expect(p2).resolves.toBe(FakeApexCharts);
  });

  it('recovers the fingerprinted URL from #page-content[data-apexcharts-runtime-src] during InstantClick mixed-cache transitions', async () => {
    document.body.innerHTML =
      '<div id="page-content" data-apexcharts-runtime-src="/assets/apexChartsRuntime-new999.js"></div>';

    const promise = loadApexCharts();
    const script = document.querySelector(
      'script[data-apex-charts-runtime-bundle="true"]',
    );
    expect(script).not.toBeNull();
    expect(script.getAttribute('src')).toBe(
      '/assets/apexChartsRuntime-new999.js',
    );

    const FakeApexCharts = jest.fn();
    window.Forem = { ApexCharts: FakeApexCharts };
    script.dispatchEvent(new Event('load'));

    await expect(promise).resolves.toBe(FakeApexCharts);
  });

  it('removes a failed script element so a subsequent call retries cleanly', async () => {
    document.head.innerHTML =
      '<meta name="apexcharts-runtime-script" content="/assets/apexChartsRuntime-abc123.js">';

    const failed = loadApexCharts();
    const firstScript = document.querySelector(
      'script[data-apex-charts-runtime-bundle="true"]',
    );
    firstScript.dispatchEvent(new Event('error'));
    await expect(failed).rejects.toThrow('Failed to load');

    expect(
      document.querySelector('script[data-apex-charts-runtime-bundle="true"]'),
    ).toBeNull();

    const retried = loadApexCharts();
    const retryScript = document.querySelector(
      'script[data-apex-charts-runtime-bundle="true"]',
    );
    const FakeApexCharts = jest.fn();
    window.Forem = { ApexCharts: FakeApexCharts };
    retryScript.dispatchEvent(new Event('load'));

    await expect(retried).resolves.toBe(FakeApexCharts);
  });
});
