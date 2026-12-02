import type { Metadata } from "next";
import { Suspense } from "react";
import { UserDetailView } from "./user-detail-view";

export const metadata: Metadata = { title: "User" };

export default function Page() {
  // The id is read in the browser (useParams), so the page shell needs no request data.
  return (
    <Suspense>
      <UserDetailView />
    </Suspense>
  );
}
