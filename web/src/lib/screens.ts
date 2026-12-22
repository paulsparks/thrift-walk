import cardTables from "@/assets/screens/card-tables.webp";
import casino from "@/assets/screens/casino.webp";
import casinoFloor from "@/assets/screens/casino-floor.webp";
import concourse from "@/assets/screens/concourse.webp";
import fountain from "@/assets/screens/fountain.webp";
import lobby from "@/assets/screens/lobby.webp";
import lobbyBack from "@/assets/screens/lobby-back.webp";
import players from "@/assets/screens/players.webp";
import roulette from "@/assets/screens/roulette.webp";
import slots from "@/assets/screens/slots.webp";
import stall from "@/assets/screens/stall.webp";
import stallStocked from "@/assets/screens/stall-stocked.webp";
import stallView from "@/assets/screens/stall-view.webp";

/**
 * Screenshots of the game, captured from the mall scene itself. Each has the
 * alt text to use with it. Show them with <GameShot> (components/mall).
 */
export const screens = {
    lobby: {
        src: lobby,
        alt: "The mall lobby: a teal fountain under a round skylight, benches and arcade cabinets, players walking about, and the neon Thrift Walk Mall sign over the doors to the concourse",
    },
    lobbyBack: {
        src: lobbyBack,
        alt: "The lobby seen from the concourse doors: players walking past the fountain under the round skylight, with benches, arcade cabinets and the casino entrance behind",
    },
    concourse: {
        src: concourse,
        alt: "The concourse: a checkered tile walkway with palm trees and benches between two rows of claimed stalls, each shop's name on the black sign board over its entrance, and players walking past",
    },
    stall: {
        src: stall,
        alt: "A claimed stall seen from the concourse: the shop's name on the sign board above the entrance, item photos framed on the walls and scanned items on the tables, with a player looking around inside",
    },
    stallView: {
        src: stallView,
        alt: "Looking out of a stall past scanned items on its side tables, across the concourse to the claimed stall opposite",
    },
    casino: {
        src: casino,
        alt: "The casino: a roulette table under a Place Your Bets board, the card tables behind it and slot machines along both walls, with players at the machines and the table",
    },
    casinoFloor: {
        src: casinoFloor,
        alt: "The casino from the side: players at the slot machines and the roulette table, with the blackjack, poker and baccarat tables along the back wall",
    },
    cardTables: {
        src: cardTables,
        alt: "The card tables mid-game: a blackjack hand dealt on the near table, with players at the poker and baccarat tables beyond and the roulette wheel to the side",
    },
    stallStocked: {
        src: stallStocked,
        alt: "Inside a stall: 3D scans of real items (a model cannon, tissue boxes and bottles of motor oil) on the three display tables, with photos of items framed on the walls",
    },
    players: {
        src: players,
        alt: "Player avatars in the concourse with their name tags above them, one with a chat message over their head",
    },
    fountain: {
        src: fountain,
        alt: "The lobby fountain, with players beside it and the neon Thrift Walk Mall sign over the doors to the concourse",
    },
    roulette: {
        src: roulette,
        alt: "Close on the roulette table: the wheel with the ball resting in a pocket, chips on the betting layout and players standing at the table",
    },
    slots: {
        src: slots,
        alt: "Players at a row of slot machines along the casino wall",
    },
} as const;

export type ScreenName = keyof typeof screens;
