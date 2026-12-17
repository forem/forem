import { useState, useEffect, useMemo } from 'preact/hooks';

/**
 * Pre-defined breakpoints for width.
 *
 * Note: These were copied from _import.scss.
 */
export const BREAKPOINTS = Object.freeze({
  ExtraSmall: 480,
  Small: 640,
  Medium: 768,
  Large: 1024,
  ExtraLarge: 1280,
});

/**
 * A custom Preact hook for evaluating whether or not a CSS media query is matched or not.
 *
 * @param {string} query The media query to evaluate.
 *
 * @returns {boolean} True if the media query is matched, false otherwise.
 *
 * @example
 * import { useMediaQuery } from '@components/useMediaQuery';
 *
 * function SomeComponent({ query }) {
 *    const matchesBreakpoint = useMediaQuery(query);
 *
 *    if (!matchesBreakpoint) {
 *      return null;
 *    }
 *
 *    return <SomeComponentThatMatchesMediaQuery />
 * }
 */
export const useMediaQuery = (query) => {
  // A parent can re-render during the same resize that crosses a child's
  // breakpoint. Keep the child's listener alive until its query changes.
  const mediaQuery = useMemo(() => window.matchMedia(query), [query]);

  const [match, setMatch] = useState(!!mediaQuery.matches);

  useEffect(() => {
    const handler = () => {
      setMatch(!!mediaQuery.matches);
    };
    mediaQuery.addListener(handler);
    handler();

    return () => mediaQuery.removeListener(handler);
  }, [mediaQuery]);

  return match;
};
