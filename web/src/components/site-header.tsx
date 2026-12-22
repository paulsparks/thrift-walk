"use client";

import { IconLogout, IconMenu2, IconUser } from "@tabler/icons-react";
import Link from "next/link";
import { usePathname } from "next/navigation";
import { useEffect, useRef } from "react";

import { ThemeToggle } from "./theme-toggle";
import { ThriftWalkLogo } from "./thriftwalk-logo";

const navLinks = [
    { label: "Home", href: "/" },
    { label: "My Stores", href: "/my-store" },
    { label: "Leaderboards", href: "/leaderboards" },
    { label: "Help", href: "/help" },
    { label: "About", href: "/about" },
];

// The mobile menu also carries the account links, whose header icons are
// hidden on phones.
const menuLinks = [...navLinks, { label: "Profile", href: "/profile" }];

const SIGN_OUT_FORM = "site-sign-out";

function isCurrent(pathname: string, href: string) {
    return href === "/" ? pathname === "/" : pathname.startsWith(href);
}

export function SiteHeader({ member }: { member: boolean }) {
    const pathname = usePathname();
    const menu = useRef<HTMLDetailsElement>(null);

    // Close the mobile menu on a click outside it or on Escape.
    useEffect(() => {
        function onPointer(event: PointerEvent) {
            const details = menu.current;
            if (details?.open && !details.contains(event.target as Node))
                details.open = false;
        }
        function onKey(event: KeyboardEvent) {
            if (event.key === "Escape" && menu.current?.open) {
                menu.current.open = false;
                menu.current.querySelector("summary")?.focus();
            }
        }
        document.addEventListener("pointerdown", onPointer);
        document.addEventListener("keydown", onKey);
        return () => {
            document.removeEventListener("pointerdown", onPointer);
            document.removeEventListener("keydown", onKey);
        };
    }, []);

    // Terms and Privacy are open to visitors who are not signed in. Every
    // other link here would only send them to the sign-in page, so they get
    // the logo, the theme switch and a way in.
    if (!member) {
        return (
            <header className="sticky top-0 z-20 bg-base-100">
                <div className="navbar mx-auto max-w-6xl gap-2 px-4 sm:px-6">
                    <div className="navbar-start min-w-0 flex-1">
                        <Link
                            href="/sign-in"
                            className="flex min-w-0 items-center gap-2 font-display text-xl font-extrabold tracking-tight sm:gap-2.5 sm:text-2xl"
                        >
                            <ThriftWalkLogo size={36} className="shrink-0" />
                            ThriftWalk
                        </Link>
                    </div>
                    <div className="navbar-end w-auto shrink-0 gap-1 sm:gap-2">
                        <ThemeToggle />
                        <Link
                            href="/sign-in"
                            className="btn btn-secondary btn-sm sm:btn-md max-sm:h-11 max-sm:px-4"
                        >
                            Sign in
                        </Link>
                    </div>
                </div>
                <div className="wall-stripes" aria-hidden="true" />
                <div className="border-b-2 border-base-content" />
            </header>
        );
    }

    return (
        <header className="sticky top-0 z-20 bg-base-100">
            <div className="navbar mx-auto max-w-6xl gap-2 px-4 sm:px-6">
                <div className="navbar-start min-w-0 gap-1 max-sm:w-auto max-sm:flex-1 sm:gap-0">
                    <details ref={menu} className="dropdown lg:hidden">
                        <summary
                            className="btn btn-ghost btn-square size-11 list-none shadow-none"
                            aria-label="Menu"
                        >
                            <IconMenu2 size={24} aria-hidden="true" />
                        </summary>
                        <ul className="menu dropdown-content z-30 mt-3 w-60 rounded-box border-2 border-base-content bg-base-100 p-2 text-base hard-shadow-sm">
                            {menuLinks.map((l) => (
                                <li key={l.label}>
                                    <Link
                                        href={l.href}
                                        className={
                                            isCurrent(pathname, l.href)
                                                ? "menu-active py-3"
                                                : "py-3"
                                        }
                                        aria-current={
                                            isCurrent(pathname, l.href)
                                                ? "page"
                                                : undefined
                                        }
                                        onClick={() => {
                                            // Client-side navigation keeps the
                                            // header mounted, so close the menu.
                                            if (menu.current)
                                                menu.current.open = false;
                                        }}
                                    >
                                        {l.label}
                                    </Link>
                                </li>
                            ))}
                            <li>
                                {/* Submits the sign-out form below. */}
                                <button
                                    type="submit"
                                    form={SIGN_OUT_FORM}
                                    className="py-3"
                                >
                                    Sign out
                                </button>
                            </li>
                        </ul>
                    </details>
                    <Link
                        href="/"
                        className="flex min-w-0 items-center gap-2 font-display text-xl font-extrabold tracking-tight sm:gap-2.5 sm:text-2xl"
                    >
                        <ThriftWalkLogo size={36} className="shrink-0" />
                        {/* Narrow phones have no room for the name beside the
                            menu, theme and "Enter the mall" buttons: the logo
                            stands alone there, and the name stays for screen
                            readers. */}
                        <span className="max-[400px]:sr-only">ThriftWalk</span>
                    </Link>
                </div>
                <nav className="navbar-center hidden lg:flex" aria-label="Main">
                    <ul className="menu menu-horizontal gap-1 font-medium">
                        {navLinks.map((l) => (
                            <li key={l.label}>
                                <Link
                                    href={l.href}
                                    className={
                                        isCurrent(pathname, l.href)
                                            ? "menu-active"
                                            : undefined
                                    }
                                    aria-current={
                                        isCurrent(pathname, l.href)
                                            ? "page"
                                            : undefined
                                    }
                                >
                                    {l.label}
                                </Link>
                            </li>
                        ))}
                    </ul>
                </nav>
                <div className="navbar-end gap-1 max-sm:w-auto max-sm:shrink-0 sm:gap-2">
                    <ThemeToggle />
                    <Link
                        href="/profile"
                        className="btn btn-ghost btn-circle hidden shadow-none sm:inline-flex"
                        aria-label="Profile"
                        title="Profile"
                    >
                        <IconUser size={22} aria-hidden="true" />
                    </Link>
                    <button
                        type="submit"
                        form={SIGN_OUT_FORM}
                        className="btn btn-ghost btn-circle hidden shadow-none lg:inline-flex"
                        aria-label="Sign out"
                        title="Sign out"
                    >
                        <IconLogout size={22} aria-hidden="true" />
                    </button>
                    {/* A plain link: /play is a route handler that redirects
                        to the game, not a page to prefetch or route to. */}
                    <a
                        href="/play"
                        className="btn btn-secondary btn-sm sm:btn-md max-sm:h-11 max-sm:px-4"
                    >
                        Enter the mall
                    </a>
                </div>
            </div>
            {/* Signing out is a POST from this site, which proxy.ts checks,
                so a link elsewhere cannot sign anyone out. Both Sign out
                buttons submit this form; it works without JavaScript. */}
            <form id={SIGN_OUT_FORM} method="post" action="/sign-out" hidden />
            {/* The wall's rails, then the floor line. */}
            <div className="wall-stripes" aria-hidden="true" />
            <div className="border-b-2 border-base-content" />
        </header>
    );
}
