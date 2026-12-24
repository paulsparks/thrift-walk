import { IconArrowLeft } from "@tabler/icons-react";
import Link from "next/link";
import { redirect } from "next/navigation";

import { WallShapes } from "@/components/mall";
import { ProfileEditor } from "@/components/profile-editor";
import { getSessionDb } from "@/lib/session-db";

export const metadata = { title: "Edit profile" };

export default async function EditProfile() {
    const session = await getSessionDb();
    if (!session) redirect("/sign-in?redirect=/profile/edit");
    const user = await session.db.user.findUniqueOrThrow({
        where: { id: session.user.id },
        select: { id: true, name: true, image: true, bio: true },
    });
    return (
        <main className="relative overflow-hidden bg-base-200">
            <WallShapes className="absolute -left-10 top-24 hidden w-56 opacity-90 xl:block" />
            <WallShapes
                flip
                className="absolute -right-10 bottom-16 hidden w-56 opacity-90 xl:block"
            />
            <div className="relative mx-auto max-w-2xl px-6 py-12 lg:py-16">
                <Link
                    href="/profile"
                    className="link flex min-h-11 w-fit items-center gap-1.5 font-semibold"
                >
                    <IconArrowLeft size={18} aria-hidden="true" />
                    Back to profile
                </Link>
                <div className="mt-6">
                    <p className="sign text-sm">Member card</p>
                </div>
                <h1 className="mt-4 font-display text-5xl leading-tight font-extrabold tracking-tight">
                    Edit profile
                </h1>
                <p className="mt-3 mb-10 max-w-xl text-lg opacity-80">
                    Change your display name, photo and bio.
                </p>
                <ProfileEditor user={user} />
            </div>
        </main>
    );
}
