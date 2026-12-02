import type { Metadata } from "next";
import { FeaturesView } from "./features-view";

export const metadata: Metadata = { title: "Feature switches" };

export default function Page() {
  return <FeaturesView />;
}
