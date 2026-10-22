// Copies ../shared/vocabulary.json (the item list shared with the server and the phone) into
// src/lib/vocabulary.json, which the dashboard imports at build time.
//
// The copy is committed because the Docker image is built from dashboard/ alone (no ../shared
// in the build context): there the script finds no source and keeps the committed copy.
// Runs before `dev`, `build`, `typecheck` and `test:e2e`; `--check` only reports a stale copy.
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const source = join(here, "..", "..", "shared", "vocabulary.json");
const target = join(here, "..", "src", "lib", "vocabulary.json");
const check = process.argv.includes("--check");

if (!existsSync(source)) {
  console.log(
    "sync-vocabulary: ../shared/vocabulary.json not found (Docker build?), keeping the committed copy",
  );
  process.exit(0);
}
const wanted = readFileSync(source, "utf8");
const current = existsSync(target) ? readFileSync(target, "utf8") : null;
if (current === wanted) process.exit(0);
if (check) {
  console.error("sync-vocabulary: src/lib/vocabulary.json is out of date; run npm run sync-vocabulary");
  process.exit(1);
}
writeFileSync(target, wanted);
console.log("sync-vocabulary: copied shared/vocabulary.json into src/lib/vocabulary.json");
