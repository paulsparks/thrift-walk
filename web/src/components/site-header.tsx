"use client";

import { IconMenu2, IconUser } from "@tabler/icons-react";
import Link from "next/link";
import { usePathname } from "next/navigation";
import { useRef } from "react";

import { ThriftWalkLogo } from "./thriftwalk-logo";

const navLinks = [
    { label: "Home", href: "/" },
    { label: "About", href: "/about" },
    { label: "My Stores", href: "/my-store" },
];

// The mobile menu also links to the profile, whose header icon is hidden on
// phones.
const menuLinks = [...navLinks, { label: "Profile", href: "/profile" }];

export function SiteHeader() {
    const pathname = usePathname();
    const menu = useRef<HTMLDetailsElement>(null);

    return (
        <header className="sticky top-0 z-20 bg-base-100 border-b-2 border-base-content">
            <div className="navbar mx-auto max-w-6xl gap-2 px-4 sm:px-6">
                <div className="navbar-start min-w-0 gap-1 max-sm:w-auto max-sm:flex-1 sm:gap-0">
                    <details ref={menu} className="dropdown lg:hidden">
                        <summary
                            className="btn btn-ghost btn-square size-11 shadow-none list-none"
                            aria-label="Open menu"
                        >
                            <IconMenu2 size={24} aria-hidden="true" />
                        </summary>
                        <ul className="menu dropdown-content bg-base-100 border-2 border-base-content rounded-box z-30 mt-3 w-56 p-2 text-base">
                            {menuLinks.map((l) => (
                                <li key={l.label}>
                                    <Link
                                        href={l.href}
                                        className={
                                            pathname === l.href
                                                ? "py-3 menu-active"
                                                : "py-3"
                                        }
                                        aria-current={
                                            pathname === l.href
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
                        </ul>
                    </details>
                    <Link
                        href="/"
                        className="flex min-w-0 items-center gap-2 font-display text-xl font-extrabold tracking-tight sm:gap-2.5 sm:text-2xl"
                    >
                        <span className="grid size-9 shrink-0 place-items-center rounded-lg bg-primary text-primary-content">
                            <ThriftWalkLogo size={18} />
                        </span>
                        ThriftWalk
                    </Link>
                </div>
                <nav className="navbar-center hidden lg:flex" aria-label="Main">
                    <ul className="menu menu-horizontal gap-2 font-medium">
                        {navLinks.map((l) => (
                            <li key={l.label}>
                                <Link
                                    href={l.href}
                                    className={
                                        pathname === l.href
                                            ? "menu-active"
                                            : undefined
                                    }
                                    aria-current={
                                        pathname === l.href ? "page" : undefined
                                    }
                                >
                                    {l.label}
                                </Link>
                            </li>
                        ))}
                    </ul>
                </nav>
                <div className="navbar-end gap-2 max-sm:w-auto max-sm:shrink-0">
                    <Link
                        href="/profile"
                        className="btn btn-ghost btn-circle shadow-none hidden sm:inline-flex"
                        aria-label="Profile"
                    >
                        <IconUser size={24} aria-hidden="true" />
                    </Link>
                    <Link
                        href="/play"
                        className="btn btn-secondary btn-sm sm:btn-md max-sm:h-11 max-sm:px-4"
                    >
                        Start walking
                    </Link>
                </div>
            </div>
        </header>
    );
}
