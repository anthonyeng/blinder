"use client";

import { CheckIcon, LoaderCircleIcon } from "lucide-react";
import Link from "next/link";
import type { ComponentProps, ReactNode } from "react";
import { AppIcon } from "@/components/shell/brand-mark";
import { cn } from "@/lib/utils";

/** The translucent top bar of the family website. */
export function FamilyBar({ home = "/", children }: { home?: string; children?: ReactNode }) {
  return (
    <header className="material sticky top-0 z-30 border-b border-sidebar-border">
      <div className="mx-auto flex h-14 max-w-6xl items-center justify-between gap-4 px-5 sm:px-8">
        <Link href={home} className="flex items-center gap-2.5 rounded-lg" aria-label="Blinder home">
          <AppIcon className="size-7" />
          <span className="text-[1.05rem] font-semibold tracking-[-0.01em]">Blinder</span>
        </Link>
        <div className="flex items-center gap-4 text-sm">{children}</div>
      </div>
    </header>
  );
}

/** An inset grouped list, as in iOS Settings: white rounded card, hairline separators. */
export function Group({ children, className }: { children: ReactNode; className?: string }) {
  return (
    <div
      className={cn(
        "divide-y divide-border overflow-hidden rounded-2xl bg-card shadow-card ring-1 ring-black/[0.03]",
        className,
      )}
    >
      {children}
    </div>
  );
}

/** A labelled text field inside a Group: the label sits above the value, like Apple ID forms. */
export function Field({
  label,
  id,
  hint,
  trailing,
  className,
  ...input
}: ComponentProps<"input"> & { label: string; id: string; hint?: string; trailing?: ReactNode }) {
  return (
    <div className={cn("relative flex items-center px-4 py-2.5 focus-within:bg-primary/[0.03]", className)}>
      <div className="min-w-0 flex-1">
        <label htmlFor={id} className="block text-[0.8rem] font-medium text-muted-foreground">
          {label}
        </label>
        <input
          id={id}
          className="block h-7 w-full min-w-0 bg-transparent text-[1.0625rem] outline-none placeholder:text-muted-foreground/60"
          aria-describedby={hint ? `${id}-hint` : undefined}
          {...input}
        />
      </div>
      {trailing}
      {hint && (
        <span id={`${id}-hint`} className="sr-only">
          {hint}
        </span>
      )}
    </div>
  );
}

export function PrimaryButton({
  busy,
  children,
  className,
  ...props
}: ComponentProps<"button"> & { busy?: boolean }) {
  return (
    <button
      {...props}
      disabled={props.disabled || busy}
      className={cn(
        "inline-flex h-12 items-center justify-center gap-2 rounded-full bg-primary px-7 text-[1.0625rem] font-medium text-primary-foreground transition-[background-color,opacity] hover:bg-primary/90 disabled:opacity-50",
        className,
      )}
    >
      {busy && <LoaderCircleIcon className="size-4 animate-spin" aria-hidden="true" />}
      {children}
    </button>
  );
}

export function SecondaryButton({ className, ...props }: ComponentProps<"button">) {
  return (
    <button
      {...props}
      className={cn(
        "inline-flex h-10 items-center justify-center gap-1.5 rounded-full bg-secondary px-5 text-[0.9375rem] font-medium text-foreground transition-colors hover:bg-black/[0.09] disabled:opacity-50 dark:hover:bg-white/[0.14]",
        className,
      )}
    />
  );
}

/** A large selectable card (one choice of a radio group). */
export function ChoiceCard({
  name,
  value,
  checked,
  onChange,
  title,
  detail,
  icon,
}: {
  name: string;
  value: string;
  checked: boolean;
  onChange: () => void;
  title: string;
  detail?: string;
  icon?: ReactNode;
}) {
  return (
    <label
      className={cn(
        "relative flex cursor-pointer gap-3 rounded-2xl bg-card p-4 shadow-card ring-1 transition-[box-shadow,background-color]",
        checked ? "ring-2 ring-primary" : "ring-black/[0.06] hover:ring-black/[0.14] dark:ring-white/[0.08]",
      )}
    >
      <input
        type="radio"
        name={name}
        value={value}
        checked={checked}
        onChange={onChange}
        className="sr-only"
      />
      {icon && <span className="mt-0.5 text-primary">{icon}</span>}
      <span className="min-w-0 flex-1">
        <span className="block font-medium">{title}</span>
        {detail && <span className="mt-0.5 block text-sm leading-snug text-muted-foreground">{detail}</span>}
      </span>
      <span
        aria-hidden="true"
        className={cn(
          "mt-0.5 grid size-5 shrink-0 place-items-center rounded-full ring-1 transition-colors",
          checked ? "bg-primary text-primary-foreground ring-primary" : "ring-border",
        )}
      >
        {checked && <CheckIcon className="size-3.5" strokeWidth={3} />}
      </span>
    </label>
  );
}

/** A toggle chip (one item of a multiple-choice group). */
export function Chip({
  checked,
  onChange,
  children,
  lang,
}: {
  checked: boolean;
  onChange: () => void;
  children: ReactNode;
  lang?: string;
}) {
  return (
    <label
      className={cn(
        "inline-flex h-10 cursor-pointer items-center gap-1.5 rounded-full px-4 text-[0.9375rem] font-medium ring-1 transition-colors",
        checked
          ? "bg-primary text-primary-foreground ring-primary"
          : "bg-card text-foreground ring-black/[0.08] hover:bg-secondary dark:ring-white/[0.1]",
      )}
      lang={lang}
    >
      <input type="checkbox" checked={checked} onChange={onChange} className="sr-only" />
      {checked && <CheckIcon className="size-4" strokeWidth={2.6} aria-hidden="true" />}
      {children}
    </label>
  );
}

export function SectionTitle({ children, detail }: { children: ReactNode; detail?: ReactNode }) {
  return (
    <div className="mb-3 px-1">
      <h2 className="text-[1.25rem] font-semibold tracking-[-0.015em]">{children}</h2>
      {detail && <p className="mt-0.5 text-[0.9375rem] text-muted-foreground">{detail}</p>}
    </div>
  );
}

export function FormError({ id, children }: { id?: string; children: ReactNode }) {
  if (!children) return null;
  return (
    <p id={id} role="alert" className="mt-3 px-1 text-sm text-destructive">
      {children}
    </p>
  );
}
