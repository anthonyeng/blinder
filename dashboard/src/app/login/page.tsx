import type { Metadata } from "next";
import { BrandMark, Wordmark } from "@/components/shell/brand-mark";
import { LoginForm } from "./login-form";

export const metadata: Metadata = { title: "Sign in" };

export default function LoginPage() {
  return (
    <main className="grid min-h-dvh lg:grid-cols-[minmax(0,1.1fr)_minmax(0,1fr)]">
      <section className="ink relative flex flex-col justify-between gap-10 overflow-hidden bg-sidebar px-6 py-8 sm:px-12 lg:py-12">
        <Wordmark />
        <div className="relative max-w-md">
          <BrandMark className="mb-10 h-24 w-32 sm:h-32 sm:w-44" />
          <p className="text-[2rem] leading-[1.12] font-bold tracking-[-0.02em] text-balance sm:text-[2.5rem]">
            It sees the street. It says it out loud.
          </p>
          <p className="mt-4 text-lg text-muted-foreground">
            The Sighter dashboard: the phone&apos;s live camera, what Sighter remembers from the last ten
            minutes, and every question it answered.
          </p>
        </div>
        <p className="max-w-md text-sm text-muted-foreground">
          Faces are blurred on the phone before anything leaves it. Frames are deleted after ten minutes.
          Sighter is a helper, not a replacement for a white cane or guide dog.
        </p>
      </section>
      <section className="flex items-center px-6 py-12 sm:px-12">
        <div className="w-full max-w-sm">
          <h1 className="text-2xl font-bold tracking-[-0.02em]">Sign in</h1>
          <p className="mt-1 mb-8 text-muted-foreground">For the Sighter team and family members.</p>
          <LoginForm />
        </div>
      </section>
    </main>
  );
}
