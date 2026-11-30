import type { Metadata } from "next";
import { SignupFlow } from "./signup-flow";

export const metadata: Metadata = { title: "Get started" };

export default function SignupPage() {
  return <SignupFlow />;
}
