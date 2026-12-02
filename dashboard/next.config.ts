import type { NextConfig } from "next";

const nextConfig: NextConfig = {
  // Self-contained server for the Docker image (docker-compose `dashboard` service).
  output: "standalone",
  cacheComponents: true,
  partialPrefetching: true,
  poweredByHeader: false,
  // `next dev` refuses its hot-reload socket to hosts it does not know, and the page then never
  // finishes loading on a phone or a projector laptop. The Mac's Bonjour name, and any private LAN
  // address (`*` is one label), so a new Wi-Fi network (the demo room's) needs no edit.
  allowedDevOrigins: ["Ms-MacBook-Pro-2.local", "*.local", "192.168.*.*", "10.*.*.*", "172.*.*.*"],
  // No dev-only indicator: it floated over every page on the projector and covered buttons on
  // the admin user page. Compile and runtime errors still show.
  devIndicators: false,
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
