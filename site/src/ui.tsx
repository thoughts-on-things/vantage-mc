// Shared pieces for both pages: links, the brand mark, a small drawn icon set,
// and the scroll-reveal hook.

import { useEffect, useRef, type ReactNode } from 'react';

export const GITHUB = 'https://github.com/thoughts-on-things/vantage-mc';
export const DOWNLOADS = 'https://downloads.thoughtsonthingsllc.com';
export const BEACON = 'https://beacon-mc.io';
export const STUDIO = 'https://thoughtsonthingsllc.com';

/** Scroll-reveal: adds .in to every .reveal inside the ref once it scrolls into view. */
export function useReveal<T extends HTMLElement>() {
  const ref = useRef<T>(null);
  useEffect(() => {
    const el = ref.current;
    if (!el || !('IntersectionObserver' in window)) return;
    const io = new IntersectionObserver(
      (entries) => entries.forEach((e) => e.isIntersecting && e.target.classList.add('in')),
      { threshold: 0.12 },
    );
    el.querySelectorAll('.reveal').forEach((n) => io.observe(n));
    return () => io.disconnect();
  }, []);
  return ref;
}

/** The Vantage mark: the desktop app icon's three blocks, without its tile. */
export function Mark({ size = 22 }: { size?: number }) {
  return (
    <svg className="mark" width={size} height={size} viewBox="-26 -26 370 370" aria-hidden="true">
      <g transform="rotate(-7 164 164)">
        <rect x="0" y="92" width="164" height="164" rx="26" fill="#c9f53f" />
        <rect x="154" y="0" width="164" height="164" rx="26" fill="#d7ff5f" />
        <rect x="154" y="154" width="164" height="164" rx="26" fill="#88a938" />
        <path d="M154 154h164v36L190 318h-36z" fill="#78952f" opacity=".42" />
      </g>
    </svg>
  );
}

export function Wordmark({ href }: { href: string }) {
  return (
    <a className="wordmark" href={href}>
      <Mark />
      vantage
    </a>
  );
}

/* ---------- icons: 24×24, 2px strokes, drawn for this site ---------- */

type IconProps = { size?: number; className?: string };

function stroke(paths: ReactNode) {
  return function Icon({ size = 18, className }: IconProps) {
    return (
      <svg
        className={className}
        width={size}
        height={size}
        viewBox="0 0 24 24"
        fill="none"
        stroke="currentColor"
        strokeWidth="2"
        strokeLinecap="round"
        strokeLinejoin="round"
        aria-hidden="true"
      >
        {paths}
      </svg>
    );
  };
}

export const Icon = {
  arrow: stroke(<path d="M5 12h14m-6-6 6 6-6 6" />),
  download: stroke(
    <>
      <path d="M12 3v12" />
      <path d="m7 11 5 5 5-5" />
      <path d="M4 20h16" />
    </>,
  ),
  play: stroke(<path d="M7 4.5v15l13-7.5Z" fill="currentColor" stroke="none" />),
  zoom: stroke(
    <>
      <path d="M4 9V4h5M20 15v5h-5M15 4h5v5M9 20H4v-5" />
      <rect x="9" y="9" width="6" height="6" rx="1" />
    </>,
  ),
  gauge: stroke(
    <>
      <path d="M4.2 18a9 9 0 1 1 15.6 0" />
      <path d="m12 14 4.5-5" />
      <circle cx="12" cy="14" r="1.4" fill="currentColor" stroke="none" />
    </>,
  ),
  folder: stroke(
    <path d="M3 7a2 2 0 0 1 2-2h4l2 2.5h8a2 2 0 0 1 2 2V18a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2Z" />,
  ),
  link: stroke(
    <>
      <path d="M10 14a4 4 0 0 0 5.66 0l3-3a4 4 0 0 0-5.66-5.66l-1 1" />
      <path d="M14 10a4 4 0 0 0-5.66 0l-3 3a4 4 0 0 0 5.66 5.66l1-1" />
    </>,
  ),
  portal: stroke(
    <>
      <rect x="5" y="3" width="14" height="18" rx="1.5" />
      <path d="M9 7h6v10H9z" />
    </>,
  ),
  layers: stroke(
    <>
      <path d="m12 3 9 5-9 5-9-5Z" />
      <path d="m3 13 9 5 9-5" />
    </>,
  ),
  search: stroke(
    <>
      <circle cx="11" cy="11" r="7" />
      <path d="m20 20-4-4" />
    </>,
  ),
  cpu: stroke(
    <>
      <rect x="6" y="6" width="12" height="12" rx="2" />
      <path d="M10 2v4M14 2v4M10 18v4M14 18v4M2 10h4M2 14h4M18 10h4M18 14h4" />
    </>,
  ),
  slice: stroke(
    <>
      <path d="M3 9h18" strokeDasharray="2 3" />
      <path d="M4 13h16v6a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1Z" />
      <path d="M8 16h2M13 17h3" />
    </>,
  ),
};

export const GitHubIcon = ({ size = 15 }: IconProps) => (
  <svg viewBox="0 0 16 16" width={size} height={size} fill="currentColor" aria-hidden="true">
    <path d="M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27s1.36.09 2 .27c1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.01 8.01 0 0 0 16 8c0-4.42-3.58-8-8-8Z" />
  </svg>
);

/* Platform marks for the download buttons. */
export const WindowsIcon = ({ size = 16 }: IconProps) => (
  <svg width={size} height={size} viewBox="0 0 24 24" fill="currentColor" aria-hidden="true">
    <path d="M3 5.4 10.4 4.4V11.4H3ZM10.4 12.3V19.4L3 18.4V12.3ZM11.4 4.2 21 3V11.4H11.4ZM21 12.3V21L11.4 19.7V12.3Z" />
  </svg>
);
export const AppleIcon = ({ size = 16 }: IconProps) => (
  <svg width={size} height={size} viewBox="0 0 24 24" fill="currentColor" aria-hidden="true">
    <path d="M16.4 12.9c0-2.3 1.9-3.4 2-3.5-1.1-1.6-2.8-1.8-3.4-1.8-1.4-.2-2.8.9-3.5.9s-1.8-.8-3-.8c-1.5 0-3 .9-3.8 2.3-1.6 2.8-.4 7 1.2 9.3.8 1.1 1.7 2.4 2.9 2.3 1.2 0 1.6-.7 3-.7s1.8.7 3 .7 2-1.1 2.8-2.2c.9-1.3 1.2-2.5 1.3-2.6-.1 0-2.5-1-2.5-3.9ZM14.3 6.1c.6-.8 1.1-1.9 1-3-.9 0-2.1.6-2.7 1.4-.6.7-1.1 1.8-1 2.9 1 .1 2.1-.5 2.7-1.3Z" />
  </svg>
);
export const LinuxIcon = ({ size = 16 }: IconProps) => (
  <svg width={size} height={size} viewBox="0 0 24 24" fill="currentColor" aria-hidden="true">
    <path d="M12 2c-2 0-3.2 1.7-3.2 3.8 0 1.3.1 2.4-.6 3.6-.8 1.3-2.2 2.6-2.2 4.6 0 .8.3 1.4.3 1.9-.6.5-1.4 1-1.4 1.8 0 .6.5.9 1.2 1.1.8.2 1.4.4 2.1.9.6.5 1.3.9 2.2.9.7 0 1.3-.3 1.6-.8.3.5.9.8 1.6.8.9 0 1.6-.4 2.2-.9.7-.5 1.3-.7 2.1-.9.7-.2 1.2-.5 1.2-1.1 0-.8-.8-1.3-1.4-1.8 0-.5.3-1.1.3-1.9 0-2-1.4-3.3-2.2-4.6-.7-1.2-.6-2.3-.6-3.6C15.2 3.7 14 2 12 2Zm-1.4 4c.3 0 .6.3.6.8s-.3.8-.6.8-.6-.3-.6-.8.3-.8.6-.8Zm2.8 0c.3 0 .6.3.6.8s-.3.8-.6.8-.6-.3-.6-.8.3-.8.6-.8Zm-1.4 2.4c.8 0 1.7.5 1.7.9 0 .3-.5.5-.9.7-.3.2-.6.4-.8.4s-.5-.2-.8-.4c-.4-.2-.9-.4-.9-.7 0-.4.9-.9 1.7-.9Z" />
  </svg>
);
