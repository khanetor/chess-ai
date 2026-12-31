# Chess AI

A chess game written in Zig with [raylib](https://github.com/raylib-zig/raylib-zig). Play a friend, play an AI model, or set up a position and have a coach explain it.

![A rapid chess game against tev1, with both clocks and the move history visible](docs/screenshots/versus-ai.webp)

## Download

Get the latest build from [Releases](https://github.com/khanetor/chess-ai/releases).

| System | File | First launch |
| - | - | - |
| macOS 13+, Apple Silicon | `chess-ai-macos-arm64.zip` | The app is not notarized. If macOS blocks it, open System Settings, Privacy & Security, and choose Open Anyway |
| Windows, 64-bit | `chess-ai-windows-x86_64.zip` | If SmartScreen appears, choose More info, then Run anyway |
| Linux, 64-bit | `chess-ai-linux-x86_64.tar.gz` | Needs X11 or XWayland, and glibc 2.39 or newer |

## Modes

- **2 Players**: share one board, with or without a chess clock. Presets run from 1 + 0 bullet to 90 + 30 classical, as minutes plus seconds added per move.
- **VS AI**: play against a decision model.
- **Practice**: place any pieces, paste a FEN or pick one of 12 famous positions, such as the smothered mate or the Saavedra position. Then solve it. You move both sides. HINT shows what to play, EXPLAIN tells you why.

Move by dragging or by tapping a piece and then a square. To castle, move the king two squares or onto the rook.

## Screenshots

| Main menu | Famous positions |
| - | - |
| [![Main menu with 2 Players, VS AI, and Practice modes](docs/screenshots/menu.webp)](docs/screenshots/menu.webp) | [![Famous Positions picker previewing the Saavedra endgame](docs/screenshots/famous-positions.webp)](docs/screenshots/famous-positions.webp) |

<details>
<summary>Practice coach in action (spoils the Opera Game puzzle)</summary>

![Practice mode showing a move arrow and the coach's explanation of the Opera Game mate in two](docs/screenshots/practice-coach.webp)

</details>

## AI models

Two-player games need no AI. The rest uses two kinds of model, and each has its own server:

| Role | Works with | Server |
| - | - | - |
| AI player and HINT | Decision models such as `tev1`, `d3`, `d1` | Any server with the System One API, including Ollama |
| Coach | Language models such as `muse-glimmer`, `qwen4` | Any service with an OpenAI-compatible API, such as OpenRouter or OpenAI, and Ollama |

You can mix them freely, for example a decision model on your own computer and a hosted coach.

### AI settings

Choose **AI SETTINGS** in the menu. Enter an address for each role, and an API token if the server needs one, then press Enter. The game finds the models by itself, so you only pick one from the list.

- For a hosted service, use the address from its documentation, usually ending in `/v1`, such as `https://openrouter.ai/api/v1`. Hosted services may charge you for each hint, AI move or explanation. Finding models was tested with real services, but playing through a paid account has not been tested yet.
- Many hosted services do not say what each model can do. The game then lists all of them and waits for you to choose.
- If you leave an address empty, the game looks for [Ollama](https://ollama.com) 0.40.9 or newer on this computer. To get the models, run `ollama pull tev1` and `ollama pull muse-glimmer`.
- Each token is only sent to its own server, and is cleared when you change that address to a different server.
- The game sends only the position and the candidate moves.
- The settings are saved in `chess-ai/settings.json` in your user's settings folder. On macOS and Linux the tokens are stored there as plain text with owner-only permissions. On Windows they are kept in memory only, so enter them again after restarting the game.

### How the AI picks a move

1. A built-in search looks a few moves ahead for 0.8 seconds. It keeps up to eight moves that are within one pawn of the best one, and notes what each leads to, such as "wins 3 points" or "mate in 2".
2. The decision model rates each of those moves.
3. The highest rated move is played.

The coach does its own two-second search, which also covers weaker moves so it can explain why they fail. Language models often invent chess moves, so it is told to use only what the search found. It can still get details wrong, especially with a small model.

### How well it plays

All three decision models scored above 50% against [Stockfish 19](https://stockfishchess.org) set to 1320. Only `d1` was tested at 1700, where it mostly lost. These are small benchmark samples, not an Elo rating for the game. Stockfish had 0.1 seconds per move. A win counts 1 point and a draw half a point.

| Who picks the move | Against 1320 | Against 1700 | Average loss per move, against 1320 |
| - | - | - | - |
| `d1:3b` | 6 of 6 | 1.5 of 6 | 0.6 pawns |
| `tev1:4b` | 5 of 6 | not tested | 0.6 pawns |
| `d3:4b` | 4.5 of 6 | not tested | 0.5 pawns |
| Search only, always its top move | 10 of 10 | 5 of 6 | 0.3 pawns |
| Random move from the same shortlist | 5 of 10 | not tested | 0.6 pawns |

- **The models make the AI varied, not stronger.** Without a model, the search alone plays better. The models do beat random picks, so their judgement counts.
- **The three models are too close to rank** with so few games. `d1` is the fastest at about 2 seconds per move. `d3` and `tev1` took about 5 seconds. `tev1` sometimes used more than 20 GB in Ollama and stalled under memory pressure. Other programs were using the computer during the tests, so timings will vary.
- **Strengths:** it punishes blunders, wins material with simple tactics and can finish a won game.
- **Weaknesses:** it has no opening knowledge or long-term plan, and 4 to 8 of every 100 moves lose two pawns or more.

We also played a full game by hand with a 15 + 10 clock. The AI won a knight after a careless fork attempt, then the queen, and White resigned on move 26. Castling, checks, the clock and resigning worked as they should in that game. Promotion, en passant and losing on time were checked separately.

With `muse-glimmer-1.5:30b`, the coach explained a mate in two correctly in about 16 seconds, including loading the model. It made one small mistake about which pawn the rook attacked.

## Rules

Castling, en passant, promotion, checkmate, stalemate, threefold repetition, the fifty-move rule and insufficient material are all handled. Draws by repetition and the fifty-move rule are applied automatically. If your time runs out while your opponent has only a king, the game is a draw.

## Build from source

You need [Zig 0.17.1](https://ziglang.org/download/).

```sh
zig build run -Doptimize=safe
zig build test
```

On Debian or Ubuntu, install the libraries first:

```sh
sudo apt install libx11-dev libxrandr-dev libxinerama-dev libxi-dev libxcursor-dev libgl1-mesa-dev
```

## Release

Set the version in `build.zig.zon`, then push a matching tag such as `v0.1.0`. GitHub Actions builds all three systems and publishes the release.

## License

The code and artwork are under [GPL-3.0](LICENSE). The fonts, Lilita One and Nunito, are under the SIL Open Font License in [assets](assets).
