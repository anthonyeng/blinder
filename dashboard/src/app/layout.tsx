import type { Metadata, Viewport } from "next";
import localFont from "next/font/local";
import Script from "next/script";
import { InlineScript } from "@/components/inline-script";
import { Toaster } from "@/components/ui/sonner";
import { TooltipProvider } from "@/components/ui/tooltip";
import { themeBootScript } from "@/lib/theme";
import "./globals.css";

// Atkinson Hyperlegible was designed by the Braille Institute for low-vision readers.
// Self-hosted WOFF2, preloaded; display "block" + metric-matched fallback = no pop-in.
const atkinson = localFont({
  src: [
    { path: "./fonts/atkinson-hyperlegible-next-latin-400-normal.woff2", weight: "400" },
    { path: "./fonts/atkinson-hyperlegible-next-latin-500-normal.woff2", weight: "500" },
    { path: "./fonts/atkinson-hyperlegible-next-latin-600-normal.woff2", weight: "600" },
    { path: "./fonts/atkinson-hyperlegible-next-latin-700-normal.woff2", weight: "700" },
  ],
  variable: "--font-atkinson",
  display: "block",
  adjustFontFallback: "Arial",
});

const atkinsonMono = localFont({
  src: [
    { path: "./fonts/atkinson-hyperlegible-mono-latin-400-normal.woff2", weight: "400" },
    { path: "./fonts/atkinson-hyperlegible-mono-latin-500-normal.woff2", weight: "500" },
  ],
  variable: "--font-atkinson-mono",
  display: "block",
  adjustFontFallback: false,
});

// Only the Arabic feedback form uses it, so it is not preloaded everywhere.
const notoArabic = localFont({
  src: [
    { path: "./fonts/noto-sans-arabic-arabic-400-normal.woff2", weight: "400" },
    { path: "./fonts/noto-sans-arabic-arabic-600-normal.woff2", weight: "600" },
  ],
  variable: "--font-noto-arabic",
  display: "swap",
  preload: false,
});

export const metadata: Metadata = {
  title: { default: "Blinder", template: "%s · Blinder" },
  description: "Blinder research dashboard: live stream, stored frames, questions and answers.",
  robots: { index: false, follow: false },
};

export const viewport: Viewport = {
  themeColor: [
    { media: "(prefers-color-scheme: light)", color: "#f6f4ef" },
    { media: "(prefers-color-scheme: dark)", color: "#141619" },
  ],
};

export default function RootLayout({ children }: LayoutProps<"/">) {
  return (
    <html
      lang="en"
      suppressHydrationWarning
      className={`${atkinson.variable} ${atkinsonMono.variable} ${notoArabic.variable} h-full antialiased`}
    >
      <head>
        <InlineScript html={themeBootScript} />
      </head>
      <body className="min-h-full">
        {/* Where the API lives, decided when the container starts (see runtime-config.js/route.ts). */}
        <Script src="/runtime-config.js" strategy="beforeInteractive" />
        <TooltipProvider delayDuration={300}>{children}</TooltipProvider>
        <Toaster position="bottom-right" />
      </body>
    </html>
  );
}
