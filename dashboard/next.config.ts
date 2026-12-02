import type { NextConfig } from "next";

// Render (render.yaml): NEXT_PUBLIC_API_SAME_ORIGIN=1 makes the browser call /api on this site, and
// this server forwards it to the API (API_INTERNAL_URL, read when `next build` runs). One origin
// means first-party cookies. Without the flag nothing changes: the browser calls the API directly.
const sameOrigin = process.env.NEXT_PUBLIC_API_SAME_ORIGIN === "1";
const apiInternalUrl = (process.env.API_INTERNAL_URL ?? "").trim().replace(/\/$/, "");
if (sameOrigin && !/^https?:\/\/[^/]+$/.test(apiInternalUrl)) {
  throw new Error(
    "NEXT_PUBLIC_API_SAME_ORIGIN=1 needs API_INTERNAL_URL=https://<api host> (no path), e.g. https://blinder-api.onrender.com",
  );
}

const nextConfig: NextConfig = {
  // Self-contained server for the Docker image (docker-compose `dashboard` service).
  output: "standalone",
  cacheComponents: true,
  partialPrefetching: true,
  poweredByHeader: false,
  // `next dev` refuses its hot-reload socket to hosts it does not know, and the page then never
  // finishes loading on a phone or a projector laptop. The Mac's Bonjour name, and any private LAN
  // address (`*` is one label), so a new Wi-Fi network (the demo room's) needs no edit.
  // Tailscale (PUBLIC_HOST=tailscale): its 100.x addresses and MagicDNS names.
  allowedDevOrigins: [
    "Ms-MacBook-Pro-2.local",
    "*.local",
    "192.168.*.*",
    "10.*.*.*",
    "172.*.*.*",
    "100.*.*.*",
    "**.ts.net",
  ],
  // No dev-only indicator: it floated over every page on the projector and covered buttons on
  // the admin user page. Compile and runtime errors still show.
  devIndicators: false,
  // Same-origin build: /api/* (fetches, the NDJSON answer streams, and the WebSockets where the
  // host passes them) goes to the API. The pages poll when a WebSocket does not get through.
  async rewrites() {
    return sameOrigin ? [{ source: "/api/:path*", destination: `${apiInternalUrl}/api/:path*` }] : [];
  },
  turbopack: {
    rules: {
      "*.css": {
        loaders: ["@tailwindcss/turbopack"],
        as: "*.css",
      },
    },
  },
};

export default nextConfig;
