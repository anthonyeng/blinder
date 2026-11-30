import type { Metadata } from "next";
import { AppIcon } from "@/components/shell/brand-mark";
import { LoginForm } from "./login-form";

export const metadata: Metadata = { title: "Sign in" };

export default function LoginPage() {
  return (
    <main className="flex min-h-dvh flex-col items-center px-5 pt-16 pb-8">
      <div className="flex w-full max-w-[22rem] flex-1 flex-col justify-center text-center">
        <AppIcon className="mx-auto size-[4.5rem]" />
        <h1 className="mt-6 text-[2rem] leading-[1.1] font-semibold tracking-[-0.025em]">
          Sign in to Sighter
        </h1>
        <p className="mt-2 text-[1.0625rem] leading-snug text-balance text-muted-foreground">
          For families looking after someone who uses Sighter.
        </p>
        <LoginForm />
      </div>
      <p className="max-w-[26rem] pt-12 text-center text-xs leading-relaxed text-muted-foreground">
        Faces are blurred on the phone before anything leaves it. Frames are deleted after ten minutes.
        Sighter is a helper, not a replacement for a white cane or guide dog.
      </p>
    </main>
  );
}
