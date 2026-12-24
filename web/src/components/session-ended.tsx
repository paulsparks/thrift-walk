/**
 * Says that the session is over, for a page that may hold something half
 * typed. Signing in happens in a new tab, so nothing here is lost.
 */
export function SessionEnded({
    back,
    task,
}: {
    /** Where the new tab goes after signing in. */
    back: string;
    /** What to come back here for, such as "save". */
    task: string;
}) {
    return (
        <>
            Your session ended.{" "}
            <a
                href={`/sign-in?redirect=${encodeURIComponent(back)}`}
                target="_blank"
                rel="noopener"
                className="link font-semibold"
            >
                Sign in again in a new tab
            </a>
            , then come back here to {task}.
        </>
    );
}
