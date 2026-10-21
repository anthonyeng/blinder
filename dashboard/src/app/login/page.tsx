import type { Metadata } from "next";
import { BrandMark } from "@/components/shell/brand-mark";
import { LoginForm } from "./login-form";

export const metadata: Metadata = { title: "Sign in" };

export default function LoginPage() {
  return (
    <main className="grid min-h-dvh lg:grid-cols-[minmax(0,1.1fr)_minmax(0,1fr)]">
      <section className="flex flex-col justify-between gap-10 bg-sidebar px-6 py-8 sm:px-12 lg:py-12">
        <div className="flex items-center gap-2.5">
          <BrandMark />
          <span className="text-lg font-bold tracking-tight">Blinder</span>
        </div>
        <div className="max-w-md">
          <BrandMark className="mb-8 h-24 w-20 sm:h-32 sm:w-28" />
          <p className="text-[2rem] leading-[1.15] font-bold sm:text-[2.4rem]">
            An AI that describes the world out loud.
          </p>
          <p className="mt-4 text-lg text-muted-foreground">
            Research dashboard: the live camera stream, what Blinder remembers, and every question it
            answered.
          </p>
        </div>
        <p className="max-w-md text-sm text-muted-foreground">
          Faces are blurred on the phone before anything leaves it. Frames are deleted after the retention
          window. Blinder is a helper, not a replacement for a white cane or guide dog.
        </p>
      </section>
      <section className="flex items-center px-6 py-12 sm:px-12">
        <div className="w-full max-w-sm">
          <h1 className="text-2xl font-bold">Sign in</h1>
          <p className="mt-1 mb-8 text-muted-foreground">For the project team only.</p>
          <LoginForm />
        </div>
      </section>
    </main>
  );
}
