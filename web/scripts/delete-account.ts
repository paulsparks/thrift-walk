import { ORMError } from "@zenstackhq/orm";

import { db } from "@/lib/db";
import { resolveScanPath } from "@/lib/scan-storage";

import {
    access,
    mkdir,
    readdir,
    readFile,
    rm,
    writeFile,
} from "node:fs/promises";
import path from "node:path";
import { parseArgs } from "node:util";

// Deletes one member's account with everything the privacy page promises goes
// with it, scan folders and uploaded pictures included:
//   pnpm account:delete --email member@example.com      shows what would go
//   pnpm account:delete --id <account id> --confirm     deletes it
//
// The files go only after the database has let go of the account. A record of
// them is kept in the media folder until they are all gone, so an interrupted
// run can be finished by giving the same id again.
const USAGE =
    "Usage: account:delete (--email <exact email> | --id <account id>) [--confirm]";

type Files = { scans: string[]; images: string[] };

// Every ID here becomes a file name. Refuse anything that could name another
// folder, or the storage folder itself.
function safe(id: string): string {
    if (!/^[A-Za-z0-9_-]+$/.test(id)) throw new Error(`Unexpected ID "${id}"`);
    return id;
}
// The same folder as root() in lib/market/media.ts.
const mediaRoot = path.resolve(process.env.MEDIA_ROOT || ".media");
const RECORD = /^account-deletion-([A-Za-z0-9_-]+)\.json$/;
const recordPath = (userId: string) =>
    path.join(mediaRoot, `account-deletion-${safe(userId)}.json`);

const exists = (file: string) =>
    access(file).then(
        () => true,
        (e: NodeJS.ErrnoException) => {
            if (e.code === "ENOENT") return false;
            throw e;
        },
    );

/** What is on disk for these scans and pictures, as absolute paths. */
async function onDisk({ scans, images }: Files): Promise<string[]> {
    const found: string[] = [];
    if (scans.length) {
        // An unset or wrong folder must stop the deletion, not look empty.
        await readdir(resolveScanPath("."));
        for (const id of scans) {
            const folder = resolveScanPath(safe(id));
            if (await exists(folder)) found.push(folder);
        }
    }
    if (images.length) {
        // A picture is <id>.webp with smaller copies beside it (<id>.*.webp).
        const ids = new Set(images.map(safe));
        for (const name of await readdir(mediaRoot))
            if (name.endsWith(".webp") && ids.has(name.split(".")[0]))
                found.push(path.join(mediaRoot, name));
    }
    return found;
}

async function removeFiles(userId: string, files: Files) {
    const found = await onDisk(files);
    for (const file of found) await rm(file, { recursive: true, force: true });
    await rm(recordPath(userId), { force: true });
    console.log(`Removed ${found.length} scan folders and picture files.`);
}

/** Deletions whose account is gone but whose files are not. */
async function unfinished(): Promise<string[]> {
    const names = await readdir(mediaRoot).catch(() => [] as string[]);
    const ids = names.flatMap((name) => RECORD.exec(name)?.[1] ?? []);
    const alive = await db.user.findMany({
        where: { id: { in: ids } },
        select: { id: true },
    });
    return ids.filter((id) => !alive.some((user) => user.id === id));
}

/** No such account: finish an interrupted deletion if this ID has one. */
async function finish(id: string | undefined, confirm: boolean) {
    const waiting = await unfinished();
    if (!id || !waiting.includes(id)) {
        console.error("No account matches exactly. Nothing was deleted.");
        for (const other of waiting)
            console.error(`Unfinished deletion: --id ${other} --confirm`);
        process.exitCode = 1;
        return;
    }
    const files: Files = JSON.parse(await readFile(recordPath(id), "utf8"));
    console.log(`Account ${id} is already deleted; these files are left:`);
    for (const file of await onDisk(files)) console.log(`  ${file}`);
    if (confirm) await removeFiles(id, files);
    else console.log("Nothing was deleted. Add --confirm to remove them.");
}

async function filesOf(
    client: Pick<typeof db, "scanJob" | "imageAsset">,
    ownerId: string,
): Promise<Files> {
    const owned = { where: { ownerId }, select: { id: true } } as const;
    const scans = await client.scanJob.findMany(owned);
    const images = await client.imageAsset.findMany(owned);
    return { scans: scans.map((s) => s.id), images: images.map((i) => i.id) };
}

/**
 * Deletes the account and everything with it in the database, and returns
 * what it had on disk.
 */
async function deleteAccount(userId: string): Promise<Files> {
    return db.$transaction(async (tx) => {
        // New scans, pictures and stores need this row, so none can appear
        // between listing the files and deleting the account.
        await tx.$qb
            .selectFrom("User")
            .select("id")
            .where("id", "=", userId)
            .forUpdate()
            .executeTakeFirstOrThrow();
        const current = await filesOf(tx, userId);
        await onDisk(current);
        if (current.scans.length || current.images.length) {
            await mkdir(mediaRoot, { recursive: true });
            await writeFile(recordPath(userId), JSON.stringify(current), {
                mode: 0o600,
                flush: true,
            });
        }
        // Stores first: an item keeps the scan it shows from being deleted.
        await tx.store.deleteMany({ where: { ownerId: userId } });
        await tx.user.delete({ where: { id: userId } });
        return current;
    });
}

// A bet of the member's being settled at this moment holds their tokens and
// waits for the account, while the deletion holds the account and waits for
// the tokens. The database then ends one of the two. If that is the deletion,
// nothing was deleted, and it can simply be done again.
const DEADLOCK = "40P01";
async function untilNoDeadlock<T>(work: () => Promise<T>): Promise<T> {
    for (let attempt = 1; ; attempt++)
        try {
            return await work();
        } catch (e) {
            const code = e instanceof ORMError && e.dbErrorCode;
            if (code !== DEADLOCK || attempt === 5) throw e;
        }
}

async function main() {
    const { values } = parseArgs({
        options: {
            email: { type: "string" },
            id: { type: "string" },
            confirm: { type: "boolean", default: false },
        },
    });
    const { email, id, confirm } = values;
    if (!email === !id) throw new Error("Give either --email or --id.");

    const user = await db.user.findUnique({
        where: id ? { id } : { email: email as string },
        select: { id: true, name: true, email: true, role: true },
    });
    if (!user) return finish(id, confirm);

    const files = await filesOf(db, user.id);
    const found = await onDisk(files);
    const stores = await db.store.count({ where: { ownerId: user.id } });
    const items = await db.item.count({
        where: { store: { ownerId: user.id } },
    });
    console.log(`Account ${user.id}: ${user.name} <${user.email}>, ${user.role}
  ${stores} stores with ${items} items
  ${files.scans.length} scans and ${files.images.length} pictures
  its profile, sign-ins, wishlist, stall, tokens and level
  ${found.length} scan folders and picture files on disk:`);
    for (const file of found) console.log(`    ${file}`);
    if (!confirm) {
        console.log(
            `Nothing was deleted. To delete all of this for good: --id ${user.id} --confirm`,
        );
        return;
    }

    const removed = await untilNoDeadlock(() => deleteAccount(user.id));
    console.log(`Deleted account ${user.id}.`);
    try {
        await removeFiles(user.id, removed);
    } catch (e) {
        throw new Error(
            `Some files are left (${(e as Error).message}). To finish: --id ${user.id} --confirm`,
        );
    }
}

main()
    .catch((e: NodeJS.ErrnoException) => {
        console.error(`Account deletion failed: ${e.message}`);
        if (e.code?.startsWith("ERR_PARSE_ARGS") || !process.argv[2])
            console.error(USAGE);
        process.exitCode = 1;
    })
    .finally(() => db.$disconnect());
