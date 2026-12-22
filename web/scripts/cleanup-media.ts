import { db } from "@/lib/db";
import { cleanupMedia } from "@/lib/market/media";

cleanupMedia()
    .catch((e) => {
        console.error("Media cleanup failed", e);
        process.exitCode = 1;
    })
    .finally(() => db.$disconnect());
