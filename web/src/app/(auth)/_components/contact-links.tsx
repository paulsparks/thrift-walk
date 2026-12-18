import { IconBrandDiscord, IconMail } from "@tabler/icons-react";

import type { SiteConfig } from "@/lib/site-config";

/**
 * Buttons to reach the team: the Discord invite and the contact email, each
 * left out when it is not configured. Renders nothing if neither is set.
 */
export function ContactLinks({ discordUrl, contactEmail }: SiteConfig) {
    if (!discordUrl && !contactEmail) return null;
    return (
        <ul className="flex flex-col gap-3 sm:flex-row sm:flex-wrap">
            {discordUrl && (
                <li>
                    <a
                        href={discordUrl}
                        target="_blank"
                        rel="noopener noreferrer"
                        className="btn btn-secondary h-11 w-full text-base sm:w-auto"
                    >
                        <IconBrandDiscord size={20} aria-hidden="true" />
                        Discord
                        <span className="sr-only"> (opens in a new tab)</span>
                    </a>
                </li>
            )}
            {contactEmail && (
                <li>
                    <a
                        href={`mailto:${contactEmail}`}
                        className="btn btn-ghost-outline h-11 border-base-content w-full text-base sm:w-auto"
                    >
                        <IconMail size={20} aria-hidden="true" />
                        {contactEmail}
                    </a>
                </li>
            )}
        </ul>
    );
}
