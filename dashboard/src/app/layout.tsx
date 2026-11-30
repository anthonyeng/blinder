import type { Metadata, Viewport } from "next";
import localFont from "next/font/local";
import Script from "next/script";
import { InlineScript } from "@/components/inline-script";
import { Toaster } from "@/components/ui/sonner";
import { TooltipProvider } from "@/components/ui/tooltip";
import { themeBootScript } from "@/lib/theme";
import "./globals.css";

// The UI font is the system's: San Francisco on Apple devices (see globals.css).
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
  title: { default: "Sighter", template: "%s · Sighter" },
  description: "Sighter dashboard: live stream, stored frames, questions and answers.",
  robots: { index: false, follow: false },
};

export const viewport: Viewport = {
  themeColor: [
    { media: "(prefers-color-scheme: light)", color: "#f5f5f7" },
    { media: "(prefers-color-scheme: dark)", color: "#000000" },
  ],
};

export default function RootLayout({ children }: LayoutProps<"/">) {
  return (
    <html lang="en" suppressHydrationWarning className={`${notoArabic.variable} h-full antialiased`}>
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
