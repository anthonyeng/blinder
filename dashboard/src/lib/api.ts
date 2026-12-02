// Browser-side API client. Every request sends the admin session cookie
// (credentials: "include"); a 401 anywhere sends the user to /login.

export class ApiError extends Error {
  constructor(
    public status: number,
    message: string,
  ) {
    super(message);
    this.name = "ApiError";
  }
}

/**
 * A 422 (the server's input validation) in words for a person: "Value error, not a valid email
 * address" becomes "Enter a valid email address."; anything else loses pydantic's "Value error, "
 * prefix and reads as a sentence. Null for any other error.
 */
export function validationMessage(err: unknown): string | null {
  if (!(err instanceof ApiError) || err.status !== 422) return null;
  if (/e-?mail/i.test(err.message)) return "Enter a valid email address.";
  const text = err.message
    .split("; ")[0]!
    .replace(/^(value|assertion) error,\s*/i, "")
    .trim();
  if (!text) return "Check what you entered and try again.";
  const sentence = text[0]!.toUpperCase() + text.slice(1);
  return /[.!?]$/.test(sentence) ? sentence : `${sentence}.`;
}

declare global {
  interface Window {
    /** Set by /runtime-config.js before the app hydrates. */
    __BLINDER_CONFIG__?: { apiUrl?: string };
  }
}

/**
 * Built with NEXT_PUBLIC_API_SAME_ORIGIN=1 (Render): the browser calls /api on this very site and
 * next.config.ts forwards it to API_INTERNAL_URL. One origin, so the session cookies are first-party
 * (onrender.com is a public suffix: a cookie from another *.onrender.com host is third-party, and
 * Safari/iOS drop it).
 */
const SAME_ORIGIN = process.env.NEXT_PUBLIC_API_SAME_ORIGIN === "1";

/**
 * Base URL of the Blinder API: this site's own origin in a same-origin build, else the runtime
 * setting from /runtime-config.js, else NEXT_PUBLIC_API_URL from the build, else <same host>:8000.
 */
export function apiBase(): string {
  if (SAME_ORIGIN) {
    if (typeof window !== "undefined") return window.location.origin;
    return (process.env.API_INTERNAL_URL || "http://localhost:8000").replace(/\/$/, "");
  }
  const runtime = typeof window === "undefined" ? undefined : window.__BLINDER_CONFIG__?.apiUrl;
  const configured = runtime || process.env.NEXT_PUBLIC_API_URL;
  if (configured) return configured.replace(/\/$/, "");
  if (typeof window === "undefined") return "http://localhost:8000";
  return `${window.location.protocol}//${window.location.hostname}:8000`;
}

/** Absolute URL for an API path such as "/api/frames/<id>/image". */
export function apiUrl(path: string): string {
  if (/^https?:\/\//.test(path)) return path;
  return `${apiBase()}${path.startsWith("/") ? path : `/${path}`}`;
}

export function wsUrl(path = "/api/ws"): string {
  return apiUrl(path).replace(/^http/, "ws");
}

let redirecting = false;

/** Send the browser to /login, remembering where it was. Public pages opt out. */
export function goToLogin(): void {
  if (typeof window === "undefined" || redirecting) return;
  const { pathname, search } = window.location;
  if (pathname.startsWith("/login") || pathname === "/feedback" || pathname.startsWith("/signup")) return;
  redirecting = true;
  const next = encodeURIComponent(pathname + search);
  // A full page load on purpose: it drops the socket and every cached list.
  // eslint-disable-next-line @next/next/no-location-assign-relative-destination
  window.location.assign(`/login?next=${next}`);
}

interface FetchOptions extends Omit<RequestInit, "body"> {
  json?: unknown;
  body?: BodyInit | null;
  /** Do not redirect to /login on 401 (login page, public pages). */
  allowUnauthorized?: boolean;
}

export async function apiFetch(path: string, options: FetchOptions = {}): Promise<Response> {
  const { json, allowUnauthorized, headers, ...init } = options;
  const finalHeaders = new Headers(headers);
  let body = init.body;
  if (json !== undefined) {
    finalHeaders.set("Content-Type", "application/json");
    body = JSON.stringify(json);
  }
  let res: Response;
  try {
    res = await fetch(apiUrl(path), {
      ...init,
      body,
      headers: finalHeaders,
      credentials: "include",
    });
  } catch {
    throw new ApiError(0, "Cannot reach the Blinder server.");
  }
  if (res.status === 401 && !allowUnauthorized) {
    goToLogin();
    throw new ApiError(401, "Signed out.");
  }
  if (!res.ok) {
    throw new ApiError(res.status, await errorDetail(res));
  }
  return res;
}

export async function apiJson<T>(path: string, options: FetchOptions = {}): Promise<T> {
  const res = await apiFetch(path, options);
  if (res.status === 204) return undefined as T;
  return (await res.json()) as T;
}

async function errorDetail(res: Response): Promise<string> {
  try {
    const data = (await res.json()) as { detail?: unknown };
    if (typeof data.detail === "string") return data.detail;
    if (Array.isArray(data.detail)) {
      // FastAPI validation errors: [{loc, msg, type}]
      return data.detail
        .map((d) => (typeof d === "object" && d && "msg" in d ? String(d.msg) : String(d)))
        .join("; ");
    }
  } catch {
    // not JSON
  }
  return `${res.status} ${res.statusText || "error"}`;
}
