/**
 * A <script> that runs while the HTML is parsed (before first paint). On the
 * client it renders as inert text/plain so React never warns about script tags.
 */
export function InlineScript({ html }: { html: string }) {
  return (
    <script
      type={typeof window === "undefined" ? "text/javascript" : "text/plain"}
      suppressHydrationWarning
      dangerouslySetInnerHTML={{ __html: html }}
    />
  );
}
