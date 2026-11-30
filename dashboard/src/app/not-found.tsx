import Link from "next/link";
import { AppIcon } from "@/components/shell/brand-mark";

export default function NotFound() {
  return (
    <main className="mx-auto flex min-h-dvh max-w-md flex-col justify-center px-6">
      <AppIcon className="mb-6 size-14" />
      <h1 className="text-2xl font-bold">Page not found</h1>
      <p className="mt-2 text-muted-foreground">This page does not exist in the Sighter dashboard.</p>
      <Link href="/" className="mt-6 font-medium text-primary hover:underline">
        Go to the dashboard
      </Link>
    </main>
  );
}
