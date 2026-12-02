import Link from "next/link";
import { AppIcon } from "@/components/shell/brand-mark";

/** Both ways back: a family member's home and the team's console (each asks to sign in if needed). */
export default function NotFound() {
  return (
    <main className="mx-auto flex min-h-dvh max-w-md flex-col justify-center px-6">
      <AppIcon className="mb-6 size-14" />
      <h1 className="text-2xl font-bold">Page not found</h1>
      <p className="mt-2 text-muted-foreground">This page does not exist on Sighter.</p>
      <nav aria-label="Where to go" className="mt-6 flex flex-wrap gap-x-6 gap-y-2">
        <Link href="/home" className="font-medium text-primary hover:underline">
          Family home
        </Link>
        <Link href="/" className="font-medium text-primary hover:underline">
          Team dashboard
        </Link>
      </nav>
    </main>
  );
}
