import Link from "next/link";
import { BrandMark } from "@/components/shell/brand-mark";

export default function NotFound() {
  return (
    <main className="mx-auto flex min-h-dvh max-w-md flex-col justify-center px-6">
      <BrandMark className="mb-6 h-14 w-12" />
      <h1 className="text-2xl font-bold">Page not found</h1>
      <p className="mt-2 text-muted-foreground">This page does not exist in the Blinder dashboard.</p>
      <Link href="/live" className="mt-6 font-medium underline underline-offset-4">
        Go to the live view
      </Link>
    </main>
  );
}
