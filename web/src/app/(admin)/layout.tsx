/**
 * The admin pages look like the rest of the site. They have a group of their
 * own because app/(site)/loading.tsx starts an answer, with status 200, before
 * a page has said whether it exists: here notFound() still answers 404, the
 * same as an address that doesn't exist.
 */
export { default } from "../(site)/layout";
