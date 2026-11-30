import type { Metadata } from "next";
import { AgentsView } from "./agents-view";

export const metadata: Metadata = { title: "Agent work" };

export default function Page() {
  return <AgentsView />;
}
