/**
 * Prepares a Web export of the game for the site: node pack-game.ts <folder>
 *
 * - The engine, the game data and the splash picture get a hash of their
 *   contents in their names, so browsers may keep them without asking again
 *   (web/next.config.ts). index.html keeps its name, is always asked for, and
 *   names the files that belong to it: a new build is picked up at once.
 * - A Brotli copy is written beside each, at the strongest level. That takes
 *   about a minute, far too long to do for each download.
 *
 * It changes the folder, so run it on a fresh export. The Docker build does.
 */
import { createHash } from "node:crypto";
import { readFile, rename, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { promisify } from "node:util";
import { brotliCompress, constants } from "node:zlib";

const compress = promisify(brotliCompress);

const folder = process.argv[2];
if (!folder) throw new Error("Usage: node pack-game.ts <export folder>");

async function hashOf(names: string[]) {
    const hash = createHash("sha256");
    for (const name of names) hash.update(await readFile(join(folder, name)));
    return hash.digest("hex").slice(0, 12);
}

async function compressFile(name: string) {
    const data = await readFile(join(folder, name));
    const packed = await compress(data, {
        params: {
            [constants.BROTLI_PARAM_QUALITY]: constants.BROTLI_MAX_QUALITY,
            [constants.BROTLI_PARAM_LGWIN]: constants.BROTLI_MAX_WINDOW_BITS,
            [constants.BROTLI_PARAM_SIZE_HINT]: data.length,
        },
    });
    await writeFile(join(folder, `${name}.br`), packed);
    console.log(`${name}: ${data.length} -> ${packed.length} bytes`);
}

/** Replaces text that must be there, so a changed page fails the build. */
function swap(page: string, from: string, to: string) {
    if (!page.includes(from))
        throw new Error(`index.html does not contain ${from}`);
    return page.replaceAll(from, () => to);
}

// The engine finds its parts by one name, so they share one hash.
const ENGINE = [
    "index.wasm",
    "index.js",
    "index.audio.worklet.js",
    "index.audio.position.worklet.js",
];
const engine = `index.${await hashOf(ENGINE)}`;
const pack = `index.${await hashOf(["index.pck"])}.pck`;
const splash = `index.${await hashOf(["index.png"])}.png`;

const page = await readFile(join(folder, "index.html"), "utf8");
const configText = /const GODOT_CONFIG = (\{.*\});/.exec(page)?.[1];
if (!configText) throw new Error("index.html has no GODOT_CONFIG");
const config = JSON.parse(configText);
config.executable = engine;
config.mainPack = pack;
config.fileSizes = {
    [pack]: config.fileSizes["index.pck"],
    [`${engine}.wasm`]: config.fileSizes["index.wasm"],
};

let packed = swap(page, configText, JSON.stringify(config));
packed = swap(packed, 'src="index.js"', `src="${engine}.js"`);
packed = swap(packed, 'src="index.png"', `src="${splash}"`);

const names = new Map([
    ...ENGINE.map((name) => [name, name.replace("index", engine)] as const),
    ["index.pck", pack] as const,
    ["index.png", splash] as const,
]);
for (const [from, to] of names)
    await rename(join(folder, from), join(folder, to));
await writeFile(join(folder, "index.html"), packed);
await Promise.all(
    [...names.values()].filter((name) => name !== splash).map(compressFile),
);
