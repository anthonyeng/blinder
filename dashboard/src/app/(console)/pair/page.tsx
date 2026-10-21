import type { Metadata } from "next";
import { PairView } from "./pair-view";

export const metadata: Metadata = { title: "Pair phone" };

export default function Page() {
  return <PairView />;
}
