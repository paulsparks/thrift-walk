import { Pool } from "pg";

import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import {
    chmod,
    mkdir,
    mkdtemp,
    readdir,
    readFile,
    rm,
    writeFile,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";

// Deleting a member's account with scripts/delete-account.ts, run the way an
// operator runs it.
//
// Run ONLY against a disposable Postgres server on a 554xx port: the test
// makes its own database there and drops it. Never the development database.
test("account deletion", async (t) => {
    assert.match(
        process.env.DATABASE_URL || "",
        /:554\d\d\//,
        "Use a disposable test Postgres server on a 554xx port",
    );
    const databaseName = `account_test_${randomUUID().replaceAll("-", "")}`;
    const admin = new Pool({ connectionString: process.env.DATABASE_URL });
    await admin.query(`CREATE DATABASE "${databaseName}"`);
    const url = new URL(process.env.DATABASE_URL as string);
    url.pathname = `/${databaseName}`;
    process.env.DATABASE_URL = url.href;
    const pool = new Pool({ connectionString: process.env.DATABASE_URL });
    const { db } = await import("@/lib/db");
    const storage = await mkdtemp(join(tmpdir(), "thrift-account-"));
    const scansDir = join(storage, "scans");
    const mediaDir = join(storage, "media");
    t.after(async () => {
        await db.$disconnect();
        await pool.end();
        await admin.query(`DROP DATABASE "${databaseName}"`);
        await admin.end();
        await rm(storage, { recursive: true, force: true });
    });
    for (const name of (await readdir("zenstack/migrations"))
        .filter((n) => /^\d/.test(n))
        .sort())
        await pool.query(
            await readFile(`zenstack/migrations/${name}/migration.sql`, "utf8"),
        );
    await mkdir(scansDir);
    await mkdir(mediaDir);

    function run(args: string[], env: Record<string, string> = {}) {
        const r = spawnSync(
            "node_modules/.bin/tsx",
            ["scripts/delete-account.ts", ...args],
            {
                encoding: "utf8",
                env: {
                    ...process.env,
                    SCAN_STORAGE_DIR: scansDir,
                    MEDIA_ROOT: mediaDir,
                    ...env,
                },
            },
        );
        return { status: r.status, out: r.stdout + r.stderr };
    }
    /** A member with a store, an item showing a scan and one with a picture. */
    async function member(name: string) {
        const user = await db.user.create({
            data: { name, email: `${name}@example.test`, approved: true },
        });
        const ownerId = user.id;
        const store = await db.store.create({ data: { ownerId, name } });
        const scan = await db.scanJob.create({
            data: { ownerId, name, status: "Completed" },
        });
        const image = randomUUID();
        await db.imageAsset.create({
            data: {
                id: image,
                ownerId,
                storageKey: image,
                mediaType: "image/webp",
                width: 1,
                height: 1,
                size: 1,
            },
        });
        for (const shows of [{ scanJobId: scan.id }, { imageAssetId: image }])
            await db.item.create({
                data: { name, details: "", storeId: store.id, ...shows },
            });
        await mkdir(join(scansDir, scan.id));
        await writeFile(join(scansDir, scan.id, "model.glb"), name);
        for (const copy of ["", ".frame", ".thumb"])
            await writeFile(join(mediaDir, `${image}${copy}.webp`), name);
        return { id: user.id, email: user.email, scan: scan.id, image };
    }
    /** Every row and file that belongs to a member. */
    async function state(m: Awaited<ReturnType<typeof member>>) {
        const owned = { where: { ownerId: m.id } };
        return {
            users: await db.user.count({ where: { id: m.id } }),
            stores: await db.store.count(owned),
            items: await db.item.count({
                where: { name: m.email.split("@")[0] },
            }),
            scans: await db.scanJob.count(owned),
            images: await db.imageAsset.count(owned),
            folders: (await readdir(scansDir)).filter((n) => n === m.scan)
                .length,
            files: (await readdir(mediaDir)).filter((n) =>
                n.startsWith(m.image),
            ).length,
        };
    }
    const all = {
        users: 1,
        stores: 1,
        items: 2,
        scans: 1,
        images: 1,
        folders: 1,
        files: 3,
    };
    const none = {
        users: 0,
        stores: 0,
        items: 0,
        scans: 0,
        images: 0,
        folders: 0,
        files: 0,
    };
    const alice = await member("alice");
    const bob = await member("bob");
    const carol = await member("carol");
    // Not from any account: must survive every run.
    await writeFile(join(mediaDir, "keep.txt"), "keep");

    await t.test("without --confirm nothing changes", async () => {
        for (const args of [
            ["--email", alice.email],
            ["--id", alice.id],
        ]) {
            const r = run(args);
            assert.equal(r.status, 0, r.out);
            assert.match(r.out, /Nothing was deleted/);
            assert.ok(r.out.includes(alice.id) && r.out.includes(alice.email));
            assert.ok(r.out.includes(join(scansDir, alice.scan)));
            assert.ok(!r.out.includes(bob.scan));
        }
        assert.deepEqual(await state(alice), all);
    });

    await t.test("a wrong account or storage folder is refused", async () => {
        for (const args of [
            [],
            ["--confirm"],
            ["--email", alice.email, "--id", alice.id, "--confirm"],
            ["--email", "alice", "--confirm"],
            ["--email", "%@example.test", "--confirm"],
            ["--id", "../scans", "--confirm"],
            ["--id", alice.id, "--confirm", "--typo"],
        ])
            assert.equal(run(args).status, 1, args.join(" "));
        for (const env of <Record<string, string>[]>[
            { SCAN_STORAGE_DIR: "" },
            { SCAN_STORAGE_DIR: join(storage, "missing") },
            { MEDIA_ROOT: join(storage, "missing") },
        ])
            assert.equal(run(["--id", alice.id, "--confirm"], env).status, 1);
        for (const m of [alice, bob, carol])
            assert.deepEqual(await state(m), all);
    });

    await t.test("a member whose item shows a scan is deleted", async () => {
        const r = run(["--email", alice.email, "--confirm"]);
        assert.equal(r.status, 0, r.out);
        assert.deepEqual(await state(alice), none);
        assert.deepEqual(await state(bob), all);
        assert.deepEqual(await state(carol), all);
        assert.ok((await readdir(mediaDir)).includes("keep.txt"));
        assert.ok(!(await readdir(mediaDir)).some((n) => n.endsWith(".json")));
        // Again: there is nothing left to find.
        assert.equal(run(["--id", alice.id, "--confirm"]).status, 1);
    });

    await t.test("interrupted file removal can be finished", async () => {
        await chmod(scansDir, 0o500);
        const r = run(["--id", bob.id, "--confirm"]);
        await chmod(scansDir, 0o700);
        assert.equal(r.status, 1, r.out);
        assert.ok(r.out.includes(`To finish: --id ${bob.id} --confirm`));
        const left = await state(bob);
        assert.equal(left.users, 0);
        assert.equal(left.folders, 1);

        const looked = run(["--id", bob.id]);
        assert.equal(looked.status, 0, looked.out);
        assert.deepEqual(await state(bob), left);
        assert.ok(run(["--email", bob.email]).out.includes(bob.id));

        const finished = run(["--id", bob.id, "--confirm"]);
        assert.equal(finished.status, 0, finished.out);
        assert.deepEqual(await state(bob), none);
        assert.deepEqual(await state(carol), all);
        assert.ok(!(await readdir(mediaDir)).some((n) => n.endsWith(".json")));
    });
});
