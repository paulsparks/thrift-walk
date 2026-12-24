// The deployment files: configure.sh, the Compose files and the Caddyfile.
//   node --test scripts/deploy.test.mjs
// The Compose part needs Docker's Compose plugin (it starts no containers) and
// the Caddyfile part needs Caddy: on the PATH, or CADDY=/path/to/caddy. A part
// whose program is missing is skipped.
import assert from "node:assert/strict";
import { execFileSync, spawn, spawnSync } from "node:child_process";
import {
    cpSync,
    mkdirSync,
    mkdtempSync,
    readFileSync,
    rmSync,
    writeFileSync,
} from "node:fs";
import http from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { after, before, describe, it } from "node:test";
import { fileURLToPath } from "node:url";

const repo = fileURLToPath(new URL("..", import.meta.url));
const caddy = process.env.CADDY || "caddy";
const missing = (command, ...args) =>
    spawnSync(command, args).status === 0 ? false : `needs ${command}`;

/** A folder with a checkout in it called `name`, holding the deployment files. */
function serverFolder(name = "thrift-walk") {
    const folder = mkdtempSync(join(tmpdir(), "thrift-deploy-"));
    mkdirSync(join(folder, name));
    for (const part of ["deploy", "docker-compose.yaml"])
        cpSync(join(repo, part), join(folder, name, part), { recursive: true });
    return folder;
}
const configure = (folder, args, name = "thrift-walk") =>
    spawnSync(join(folder, name, "deploy/configure.sh"), args, {
        encoding: "utf8",
    });

describe("configure.sh", () => {
    const folders = [];
    const fresh = (name) => {
        folders.push(serverFolder(name));
        return folders.at(-1);
    };
    after(() => {
        for (const folder of folders) rmSync(folder, { recursive: true });
    });

    it("takes ordinary domains and refuses what is not one", () => {
        for (const domain of [
            "example.com",
            "Market.example.com",
            "a-b.example.co.uk",
            "example.xn--p1ai",
        ]) {
            const folder = fresh();
            const run = configure(folder, [domain, "you@example.com"]);
            assert.equal(run.status, 0, `${domain}: ${run.stderr}`);
            const env = readFileSync(join(folder, ".env.production"), "utf8");
            assert.ok(
                env.includes(
                    `\nPUBLIC_ORIGIN=https://${domain.toLowerCase()}\n`,
                ),
            );
        }
        const folder = fresh();
        for (const domain of [
            "1.2.3.4",
            "a..com",
            ".example.com",
            "example.com.",
            "-a.example.com",
            "localhost",
            "https://example.com",
            "example.com/shop",
            "example.com:8443",
            "exam ple.com",
        ]) {
            const run = configure(folder, [domain, "you@example.com"]);
            assert.equal(run.status, 1, domain);
            assert.match(run.stderr, /public domain name/, domain);
        }
        for (const email of ["you", "you@example", "you@example..com"]) {
            const run = configure(folder, ["example.com", email]);
            assert.equal(run.status, 1, email);
            assert.match(run.stderr, /contact email/, email);
        }
    });

    it("refuses a folder name it cannot write down", () => {
        const name = "it's here";
        const run = configure(
            fresh(name),
            ["example.com", "you@example.com"],
            name,
        );
        assert.equal(run.status, 1);
        assert.match(run.stderr, /apostrophe/);
    });
});

describe("the Compose files", {
    skip: missing("docker", "compose", "version"),
}, () => {
    let folder;
    const file = () => join(folder, ".env.production");
    const compose = (...args) =>
        execFileSync(
            "docker",
            [
                "compose",
                "--env-file",
                file(),
                "--profile",
                "maintenance",
                ...args,
            ],
            {
                cwd: folder,
                encoding: "utf8",
                stdio: ["ignore", "pipe", "ignore"],
            },
        );
    const services = () =>
        JSON.parse(compose("config", "--format", "json")).services;

    before(() => {
        folder = serverFolder();
        const run = configure(folder, ["example.com", "you@example.com"]);
        assert.equal(run.status, 0, run.stderr);
        const overlay = [
            "COMPOSE_FILE=docker-compose.yaml:thrift-walk/deploy/runpod/compose.yaml",
            "RUNPOD_ENDPOINT_ID=endpoint",
            "RUNPOD_API_KEY=key",
            "SCAN_TRANSFER_SECRET=secret",
            "",
        ];
        writeFileSync(file(), overlay.join("\n"), { flag: "a" });
    });
    after(() => rmSync(folder, { recursive: true }));

    it("passes a password on as it was typed between the quotes", () => {
        const password = 'ab$cd#ef "g" \\h';
        const env = readFileSync(file(), "utf8");
        assert.ok(env.includes("\nSMTP_PASS=''\n"));
        writeFileSync(
            file(),
            env.replace("SMTP_PASS=''", () => `SMTP_PASS='${password}'`),
        );
        // Compose writes a dollar sign as "$$" here, to be read back in.
        assert.equal(
            services().web.environment.SMTP_PASS.replaceAll("$$", "$"),
            password,
        );
        writeFileSync(file(), env);
    });

    it("limits every service and lets none gain rights", () => {
        const all = Object.entries(services());
        assert.equal(all.length, 7);
        for (const [name, service] of all) {
            assert.ok(Number(service.mem_limit) >= 256 * 2 ** 20, name);
            assert.ok(service.pids_limit > 0, name);
            assert.deepEqual(
                service.security_opt,
                ["no-new-privileges:true"],
                name,
            );
            if (name !== "postgres")
                assert.deepEqual(service.cap_drop, ["ALL"], name);
        }
    });

    it("takes other memory ceilings from .env.production", () => {
        const env = readFileSync(file(), "utf8");
        writeFileSync(file(), `${env}WEB_MEMORY=3g\nGAME_MEMORY=0\n`);
        const { web, game } = services();
        writeFileSync(file(), env);
        assert.equal(Number(web.mem_limit), 3 * 2 ** 30);
        assert.equal(game.mem_limit, undefined); // 0 means no ceiling
    });
});

describe("the Caddyfile", { skip: missing(caddy, "version") }, () => {
    const HEADERS = [
        "strict-transport-security",
        "x-content-type-options",
        "x-frame-options",
        "content-security-policy",
        "referrer-policy",
        "permissions-policy",
    ];
    let folder;
    let port;
    let server;
    let log = "";
    // Stands in for the web app: says how much of the body reached it.
    const web = http.createServer((request, response) => {
        let bytes = 0;
        request.on("error", () => {});
        request.on("data", (chunk) => {
            bytes += chunk.length;
        });
        request.on("end", () => {
            if (request.url === "/strict")
                response.setHeader(
                    "Content-Security-Policy",
                    "default-src 'none'",
                );
            response.end(String(bytes));
        });
    });
    // Stands in for the game server, and keeps what asked for a socket.
    const sockets = [];
    const game = http.createServer().on("upgrade", (request, socket) => {
        sockets.push(request);
        socket.end(
            "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n",
        );
    });
    const SOCKET = {
        connection: "Upgrade",
        upgrade: "websocket",
        "sec-websocket-version": "13",
        "sec-websocket-key": "dGhlIHNhbXBsZSBub25jZQ==",
    };
    const listen = (target) =>
        new Promise((done) => {
            target.listen(0, "127.0.0.1", () => done(target.address().port));
        });

    /** Sends a request with a body of `size` bytes. */
    const send = (path, { size = 0, headers = {} } = {}) =>
        new Promise((done, failed) => {
            const request = http.request(
                {
                    host: "127.0.0.1",
                    port,
                    path,
                    method: size ? "POST" : "GET",
                    headers: {
                        host: `localhost:${port}`,
                        ...(size ? { "content-length": size } : {}),
                        ...headers,
                    },
                },
                (response) => {
                    let body = "";
                    response.setEncoding("utf8");
                    response.on("data", (text) => {
                        body += text;
                    });
                    response.on("end", () =>
                        done({
                            status: response.statusCode,
                            headers: response.headers,
                            body,
                        }),
                    );
                },
            );
            request.on("upgrade", ({ statusCode, headers }, socket) => {
                socket.destroy();
                done({ status: statusCode, headers, body: "" });
            });
            // A refused upload is cut off while it is still being sent.
            request.on("error", (error) => {
                if (!request.res) failed(error);
            });
            const piece = Buffer.alloc(1 << 20);
            let left = size;
            const go = () => {
                while (left > 0) {
                    const part = piece.subarray(0, Math.min(left, 1 << 20));
                    left -= part.length;
                    if (!request.write(part)) return request.once("drain", go);
                }
                request.end();
            };
            go();
        });

    before(async () => {
        folder = mkdtempSync(join(tmpdir(), "thrift-caddy-"));
        const webPort = await listen(web);
        const gamePort = await listen(game);
        const free = http.createServer();
        port = await listen(free);
        await new Promise((done) => free.close(done));
        const config = readFileSync(join(repo, "deploy/Caddyfile"), "utf8")
            // Plain HTTP on this computer: no certificates, nothing saved.
            .replace(
                /^\temail .*$/m,
                "\tadmin off\n\tauto_https off\n\tpersist_config off",
            )
            .replace("web:3000", `127.0.0.1:${webPort}`)
            .replaceAll("game:8080", `127.0.0.1:${gamePort}`);
        writeFileSync(join(folder, "Caddyfile"), config);
        server = spawn(
            caddy,
            ["run", "--config", "Caddyfile", "--adapter", "caddyfile"],
            {
                cwd: folder,
                env: {
                    ...process.env,
                    HOME: folder,
                    SITE_ADDRESS: `http://localhost:${port}`,
                },
                stdio: ["ignore", "ignore", "pipe"],
            },
        );
        server.stderr.on("data", (text) => {
            log += text;
        });
        for (let tries = 0; !log.includes("serving initial"); tries++) {
            assert.ok(tries < 100 && server.exitCode === null, log);
            await new Promise((done) => setTimeout(done, 100));
        }
    });
    after(() => {
        server?.kill();
        for (const target of [web, game]) {
            target.close();
            target.closeAllConnections();
        }
        rmSync(folder, { recursive: true, force: true });
    });

    it("gives only the real upload addresses a large body", async () => {
        const MB = 1e6;
        for (const [path, size] of [
            ["/api/scan", 211 * MB],
            ["/api/scan?from=page", 5 * MB],
            ["/api/scan-transfer/abc/model.glb?expires=1&token=x", 33 * MB],
            ["/api/market/upload", 10.6 * MB],
            ["/api/market/stores", 1 * MB],
        ]) {
            const { status, body } = await send(path, { size });
            assert.equal(status, 200, path);
            assert.equal(Number(body), size, path);
        }
        for (const [path, size] of [
            ["/api/scan", 216 * MB],
            ["/api/market/upload", 12 * MB],
            ["/api/market/stores", 2 * MB],
            // The web app does not know these as uploads.
            ["/API/SCAN", 2 * MB],
            ["/api//scan", 2 * MB],
            ["/api/%73can", 2 * MB],
            ["/api/scan/", 2 * MB],
            ["/api/scan-transfer/../market/stores", 2 * MB],
            ["/api/market/UPLOAD", 2 * MB],
            ["/api//market/upload", 2 * MB],
        ]) {
            const { status } = await send(path, { size });
            assert.equal(status, 413, path);
        }
    });

    it("adds the protective headers, but keeps a page's own", async () => {
        const page = await send("/");
        for (const name of HEADERS) assert.ok(page.headers[name], name);
        assert.match(
            page.headers["content-security-policy"],
            /frame-ancestors 'self'; object-src 'none'; base-uri 'self'/,
        );
        const strict = await send("/strict");
        assert.equal(
            strict.headers["content-security-policy"],
            "default-src 'none'",
        );
    });

    it("passes only what opens a socket on to the game server", async () => {
        const { status } = await send("/game-socket?from=page", {
            headers: { ...SOCKET, cookie: "secret=1", "x-long": "x" },
        });
        assert.equal(status, 101);
        assert.equal(sockets.length, 1);
        assert.equal(sockets[0].url, "/");
        for (const name of ["cookie", "x-long", "x-forwarded-for"])
            assert.equal(sockets[0].headers[name], undefined, name);
        for (const [name, options] of Object.entries({
            page: {},
            "no key": { headers: { ...SOCKET, "sec-websocket-key": "" } },
            "bad key": { headers: { ...SOCKET, "sec-websocket-key": "x" } },
            "old version": {
                headers: { ...SOCKET, "sec-websocket-version": "12" },
            },
            "other protocol": { headers: { ...SOCKET, upgrade: "h2c" } },
        }))
            assert.equal(
                (await send("/game-socket", options)).status,
                400,
                name,
            );
        assert.equal(sockets.length, 1);
    });

    it("answers for a server that is down, without logging secrets", async () => {
        const browser = { accept: "text/html,application/xhtml+xml" };
        game.close();
        web.close();
        web.closeAllConnections();

        const answers = [
            await send("/reset-password?token=SECRET1", {
                headers: {
                    ...browser,
                    referer: "http://a/b?x=1&token=SECRET2",
                },
            }),
            await send("/game-socket", { headers: SOCKET }),
            await send("/api/auth/reset-password/SECRET3?callbackURL=%2F"),
            await send(
                "/api/scan-transfer/a/model.glb?expires=1&token=SECRET4",
            ),
            await send("/api/newsletter/unsubscribe?rejoin=SECRET5"),
        ];
        for (const { status, headers } of answers) {
            assert.equal(status, 502);
            for (const name of HEADERS) assert.ok(headers[name], name);
            assert.equal(headers["cache-control"], "no-store");
        }
        // A browser opening a page gets something to read.
        assert.match(answers[0].headers["content-type"], /^text\/html/);
        assert.match(answers[0].body, /We’ll be right back/);
        for (const { body } of answers.slice(1)) assert.equal(body, "");

        await new Promise((done) => setTimeout(done, 200));
        // Every failure is in the log, but no token.
        assert.equal(log.match(/"status":502/g)?.length, answers.length);
        assert.match(log, /token=REDACTED/);
        assert.doesNotMatch(log, /SECRET\d/);
    });
});

it("does not say that the site runs on Next.js", async () => {
    const { default: config } = await import("../web/next.config.ts");
    assert.equal(config.poweredByHeader, false);
});
