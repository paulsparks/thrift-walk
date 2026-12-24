import { SCAN_MAX_NAME_LENGTH, scanName } from "../src/lib/scan-config";
import { validTransferToken } from "../src/lib/scan-transfer";
import assert from "node:assert/strict";
import { createHmac } from "node:crypto";
import { test } from "node:test";

process.env.SCAN_TRANSFER_SECRET = "s".repeat(32);
function sign(method: string, id: string, file: string, expires: string) {
    return createHmac("sha256", "s".repeat(32))
        .update(`${method}\n${id}\n${file}\n${expires}`)
        .digest("hex");
}
test("transfer token binds method, job, filename and expiration", () => {
    const expires = String(Math.floor(Date.now() / 1000) + 3600);
    const token = sign("GET", "scan-1", "01.jpg", expires);
    assert.equal(
        validTransferToken("GET", "scan-1", "01.jpg", expires, token),
        true,
    );
    for (const [method, id, file] of [
        ["PUT", "scan-1", "01.jpg"],
        ["GET", "scan-2", "01.jpg"],
        ["GET", "scan-1", "model.glb"],
        ["GET", "../scan-1", "01.jpg"],
    ]) {
        assert.equal(
            validTransferToken(method, id, file, expires, token),
            false,
        );
    }
    assert.equal(
        validTransferToken("GET", "scan-1", "01.jpg", expires, "bad"),
        false,
    );
});
test("expired and excessively long-lived signatures fail", () => {
    for (const delta of [-1, 7201]) {
        const expires = String(Math.floor(Date.now() / 1000) + delta);
        assert.equal(
            validTransferToken(
                "GET",
                "scan-1",
                "01.jpg",
                expires,
                sign("GET", "scan-1", "01.jpg", expires),
            ),
            false,
        );
    }
});
test("a scan's name is one readable line, whatever was typed", () => {
    for (const [typed, name] of [
        ["  Teapot ", "Teapot"],
        ["Blue\r\n\tvase\u2028two", "Blue vase two"],
        // Persian and joined emoji keep the invisible letters they need.
        ["\u0645\u06cc\u200c\u062e\u0648\u0627\u0647\u0645", undefined],
        ["Vase \u{1f469}\u200d\u{1f33e}", undefined],
        // Text that runs backwards, and a letter under a pile of accents.
        ["Vase \u202egnp.exe", "Vase gnp.exe"],
        ["Two\0 words", "Two words"],
        [`Z${"\u0301".repeat(300)}!`, `Z${"\u0301".repeat(8)}!`],
        // Cut to length without splitting an emoji.
        [`${"a".repeat(79)}\u{1f600}b`, `${"a".repeat(79)}\u{1f600}`],
        ["b".repeat(5_000_000), "b".repeat(SCAN_MAX_NAME_LENGTH)],
        ...["", " ", "\n", "\u200b\u3164", "\u202e", "\u0301"].map((blank) => [
            blank,
            "Untitled item",
        ]),
        [undefined, "Untitled item"],
        [new File([], "name"), "Untitled item"],
    ] as [unknown, string | undefined][])
        assert.equal(scanName(typed), name ?? typed);
});
