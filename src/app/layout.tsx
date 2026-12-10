import type { Metadata } from "next";
import type { ReactNode } from "react";
import "./globals.css";

export const metadata: Metadata = {
  title: "TIANAH EMPIRE",
  description:
    "TIANAH EMPIRE — Curated thrift clothing, custom dressmaking, and pattern drafting.",
};

interface RootLayoutProps {
  children: ReactNode;
}

export default function RootLayout({ children }: RootLayoutProps) {
  return (
    <html lang="en">
      <body className="bg-stone-50 text-stone-900 antialiased selection:bg-stone-900 selection:text-stone-50">
        {children}
      </body>
    </html>
  );
}
