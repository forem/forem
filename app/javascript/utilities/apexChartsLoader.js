import { createAssetBundleLoader } from './loadAssetBundle';

const APEXCHARTS_META_NAME = 'apexcharts-runtime-script';

const apexChartsBundleLoader = createAssetBundleLoader({
  metaName: APEXCHARTS_META_NAME,
  fallbackSrc: '/assets/apexChartsRuntime.js',
  dataAttribute: 'apexChartsRuntimeBundle',
  getReadyValue: () => window.Forem?.ApexCharts,
  errorMessage:
    'apexChartsRuntime bundle loaded without registering window.Forem.ApexCharts',
});

function ensureApexChartsMetaFromPageContent() {
  if (
    typeof document === 'undefined' ||
    document.querySelector(`meta[name="${APEXCHARTS_META_NAME}"]`)
  ) {
    return;
  }

  const pageContentSrc =
    document.getElementById('page-content')?.dataset?.apexchartsRuntimeSrc;
  if (!pageContentSrc) {
    return;
  }

  const meta = document.createElement('meta');
  meta.name = APEXCHARTS_META_NAME;
  meta.content = pageContentSrc;
  document.head.appendChild(meta);
}

/**
 * Lazily loads the shared `apexChartsRuntime` bundle and returns the
 * `ApexCharts` constructor.
 *
 * @returns {Promise<typeof import('apexcharts').default>}
 */
export function loadApexCharts() {
  ensureApexChartsMetaFromPageContent();
  return apexChartsBundleLoader.load();
}

export function resetApexChartsLoaderForTests() {
  apexChartsBundleLoader.reset();
}
