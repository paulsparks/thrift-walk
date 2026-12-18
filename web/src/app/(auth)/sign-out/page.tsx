import type { Metadata } from "next";
import { headers } from "next/headers";
import Link from "next/link";
import { redirect } from "next/navigation";

import { currentSession } from "@/lib/approval";

import { AuthCard } from "../_components/auth-card";

export const metadata: Metadata = { title: "Sign out" };

/**
 * Where a plain link to /sign-out lands. Signing out itself is a POST to
 * /sign-out, which proxy.ts handles (it accepts one only from this site's own
 * pages), so a link on another site cannot sign anyone out. Works without
 * JavaScript.
 */
export default async function SignOutPage() {
    const session = await currentSession(await headers());
    if (!session) redirect("/sign-in");

    return (
        <AuthCard
            eyebrow="Sign out"
            title="Sign out of ThriftWalk?"
            lead={
                <p>
                    You are signed in as{" "}
                    <span className="font-semibold break-all">
                        {session.user.email}
                    </span>
                    . Signing out ends your session in this browser, in the game
                    too.
                </p>
            }
            footer={
                <Link
                    href="/"
                    className="link inline-flex min-h-11 items-center font-semibold"
                >
                    Stay signed in
                </Link>
            }
        >
            <form method="post" action="/sign-out">
                <button
                    type="submit"
                    className="btn btn-primary h-12 w-full text-base"
                >
                    Sign out
                </button>
            </form>
        </AuthCard>
    );
}
