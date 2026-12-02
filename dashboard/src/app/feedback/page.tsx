import type { Metadata } from "next";
import { FeedbackForm } from "./feedback-form";

export const metadata: Metadata = {
  title: "Participant feedback",
  description: "Tell the Blinder team how the assistant worked for you.",
};

export default function FeedbackPage() {
  return <FeedbackForm />;
}
