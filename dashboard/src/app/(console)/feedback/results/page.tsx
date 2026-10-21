import type { Metadata } from "next";
import { FeedbackResultsView } from "./feedback-results-view";

export const metadata: Metadata = { title: "Feedback results" };

export default function Page() {
  return <FeedbackResultsView />;
}
