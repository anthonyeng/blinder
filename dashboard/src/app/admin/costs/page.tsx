import type { Metadata } from "next";
import { CostsView } from "./costs-view";

export const metadata: Metadata = { title: "AI cost & health" };

export default function Page() {
  return <CostsView />;
}
