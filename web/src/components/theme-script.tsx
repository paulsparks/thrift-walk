export const THEME_KEY = "tw-theme";
export const DAY = "thriftwalk";
export const NIGHT = "thriftwalk-night";

// Runs while the page is still being parsed, before anything is painted, so
// the saved theme is on <html> from the first frame.
const script = `try{var t=localStorage.getItem("${THEME_KEY}");if(t!=="${DAY}"&&t!=="${NIGHT}")t=matchMedia("(prefers-color-scheme: dark)").matches?"${NIGHT}":"${DAY}";document.documentElement.dataset.theme=t}catch(e){}`;

/** Put this first in <body>. <html> needs suppressHydrationWarning. */
export function ThemeScript() {
    return (
        <script
            // Rendered again in the browser it must not run a second time.
            type={
                typeof window === "undefined" ? "text/javascript" : "text/plain"
            }
            suppressHydrationWarning
            // biome-ignore lint/security/noDangerouslySetInnerHtml: a constant string, no user input
            dangerouslySetInnerHTML={{ __html: script }}
        />
    );
}
