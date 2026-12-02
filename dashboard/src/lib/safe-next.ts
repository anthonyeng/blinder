/**
 * The `?next=` page to return to after signing in: a path on this site, or null.
 *
 * Only a plain path passes. Browsers read `\` as `/` and drop tabs and newlines in URLs, so
 * `/\evil.example` and `/<tab>/evil.example` both mean `//evil.example`, another site. Anything
 * with a backslash or a control character is refused, and what is left must still resolve to
 * this origin. Pure (no `window`), so the e2e suite tests it directly.
 */
export function safeNextPath(raw: string | null | undefined, origin: string): string | null {
  if (!raw || !raw.startsWith("/") || raw.startsWith("//")) return null;
  for (const ch of raw) {
    const code = ch.charCodeAt(0);
    if (ch === "\\" || code < 0x20 || code === 0x7f) return null;
  }
  let url: URL;
  try {
    url = new URL(raw, origin);
  } catch {
    return null;
  }
  if (url.origin !== new URL(origin).origin) return null;
  const path = `${url.pathname}${url.search}${url.hash}`;
  return path.startsWith("/") && !path.startsWith("//") ? path : null;
}
