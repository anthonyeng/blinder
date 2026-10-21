import { connection } from "next/server";

/**
 * Read an environment variable when the request arrives. Going through a parameter
 * keeps the bundler from inlining `process.env.NEXT_PUBLIC_*` at build time.
 */
function runtimeEnv(name: string): string | undefined {
  return process.env[name];
}

/**
 * Runtime settings for the browser, read when the request arrives rather than at
 * build time, so one Docker image works on any host. `BLINDER_API_URL` (or the
 * NEXT_PUBLIC_API_URL that docker-compose passes) overrides where the API lives;
 * empty means "same host, port 8000".
 */
export async function GET() {
  await connection();
  const apiUrl = runtimeEnv("BLINDER_API_URL") || runtimeEnv("NEXT_PUBLIC_API_URL") || "";
  return new Response(`window.__BLINDER_CONFIG__=${JSON.stringify({ apiUrl })};`, {
    headers: {
      "Content-Type": "application/javascript; charset=utf-8",
      "Cache-Control": "no-store",
    },
  });
}
