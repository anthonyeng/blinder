import type { NextConfig } from "next";

const nextConfig: NextConfig = {
  // Self-contained server for the Docker image (docker-compose `dashboard` service).
  output: "standalone",
  cacheComponents: true,
  partialPrefetching: true,
  poweredByHeader: false,
  // `next dev` refuses its hot-reload socket to hosts it does not know, and the page then never
  // finishes loading on a phone. The Mac's Bonjour name and the Wi-Fi addresses it has had.
  allowedDevOrigins: ["Ms-MacBook-Pro-2.local", "*.local", "192.168.10.36", "192.168.10.53", "192.168.0.118"],
  // Keep the dev-only indicator away from the sidebar's sign-out button.
  devIndicators: { position: "bottom-right" },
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
