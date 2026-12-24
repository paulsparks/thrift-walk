// A part's headers are its field name, file name and type. File names have at
// most 255 characters, so this is far more than a browser sends.
const HEADER_LIMIT = 8192;

/**
 * Counts the parts of an uploaded form while its body streams in, so that it
 * can be refused before Request.formData() sees it. That parser takes the
 * whole body at once and holds up every other request meanwhile: 10 MB of
 * empty parts, or of header lines, takes it half a second, where one 10 MB
 * photo takes a few milliseconds.
 *
 * Give the returned function every chunk, in order. It answers false once the
 * form has more than `maxParts` parts, or a part with overlong headers; do not
 * parse the body then. Undefined if the body is not a plain multipart form:
 * refuse it, as formData() reads other kinds too, at the same cost.
 */
export function multipartLimit(contentType: string | null, maxParts: number) {
    // Only the header browsers send. With anything more in it, the parser
    // might settle on another boundary than the one counted here.
    const boundary =
        /^multipart\/form-data; ?boundary=("?)([\w'()+./:=?-]{1,70})\1$/i.exec(
            contentType ?? "",
        )?.[2];
    if (!boundary) return undefined;
    const delimiter = Buffer.from(`--${boundary}`);
    let fits = true;
    let delimiters = 0;
    let inHeaders = false;
    // What has not been looked at yet, or may be the start of something that
    // ends in the next chunk.
    let rest = Buffer.alloc(0);
    return (chunk: Uint8Array): boolean => {
        if (!fits) return false;
        rest = Buffer.concat([rest, chunk]);
        while (true) {
            // Each part is a delimiter, header lines, an empty line and data.
            const mark = inHeaders ? "\r\n\r\n" : delimiter;
            const at = rest.indexOf(mark);
            if (inHeaders && (at < 0 ? rest.length : at) > HEADER_LIMIT)
                fits = false;
            // One more delimiter ends the form.
            else if (!inHeaders && at >= 0 && ++delimiters > maxParts + 1)
                fits = false;
            if (!fits) {
                rest = Buffer.alloc(0);
                return false;
            }
            if (at < 0) {
                // Copied, so that it does not keep the whole chunk in memory.
                if (!inHeaders)
                    rest = Buffer.from(
                        rest.subarray(
                            Math.max(0, rest.length - delimiter.length + 1),
                        ),
                    );
                return true;
            }
            rest = rest.subarray(at + mark.length);
            inHeaders = !inHeaders;
        }
    };
}
