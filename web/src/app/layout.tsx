import type { Metadata, Viewport } from "next";
import { Bricolage_Grotesque, Instrument_Sans } from "next/font/google";
import localFont from "next/font/local";

import { Providers } from "@/components/Providers";
import { ThemeScript } from "@/components/theme-script";
import "./globals.css";

const bricolage = Bricolage_Grotesque({
    variable: "--font-bricolage",
    subsets: ["latin"],
});

const instrument = Instrument_Sans({
    variable: "--font-instrument",
    subsets: ["latin"],
});

// The font on the signs in the game (game/resources/fonts, SIL Open Font
// License: see fonts/SimplyMono-OFL.txt).
const simplyMono = localFont({
    variable: "--font-simply-mono",
    src: [
        { path: "./fonts/SimplyMono-Book.ttf", weight: "400", style: "normal" },
        { path: "./fonts/SimplyMono-Bold.ttf", weight: "700", style: "normal" },
    ],
    display: "swap",
});

export const metadata: Metadata = {
    // Pages set a short title ("About"); the template adds the site name.
    title: { default: "ThriftWalk", template: "%s | ThriftWalk" },
    description:
        "Walk a retro mall, browse stalls of real items for sale, new, handmade and second-hand, shown as photos and 3D scans, and set up a stall of your own.",
    applicationName: "ThriftWalk",
};

export const viewport: Viewport = {
    themeColor: [
        { media: "(prefers-color-scheme: light)", color: "#f4f1de" },
        { media: "(prefers-color-scheme: dark)", color: "#1e222a" },
    ],
};

export default function RootLayout({ children }: LayoutProps<"/">) {
    return (
        <html
            lang="en"
            className={`${bricolage.variable} ${instrument.variable} ${simplyMono.variable} h-full antialiased`}
            // The theme script sets data-theme before React loads.
            suppressHydrationWarning
        >
            <body className="flex min-h-full flex-col bg-base-100 font-sans text-lg text-base-content">
                <ThemeScript />
                <Providers>{children}</Providers>
            </body>
        </html>
    );
}
