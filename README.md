# Chess AI

A chess game written in Zig with [raylib](https://github.com/raylib-zig/raylib-zig). Play a friend, play a local AI model, or set up a position and have a coach explain it.

## Download

Get the latest build from [Releases](https://github.com/khanetor/chess-ai/releases).

| System | File | First launch |
| - | - | - |
| macOS 13+, Apple Silicon | `chess-ai-macos-arm64.zip` | The app is not notarized. If macOS blocks it, open System Settings, Privacy & Security, and choose Open Anyway |
| Windows, 64-bit | `chess-ai-windows-x86_64.zip` | If SmartScreen appears, choose More info, then Run anyway |
| Linux, 64-bit | `chess-ai-linux-x86_64.tar.gz` | Needs X11 or XWayland, and glibc 2.39 or newer |

## Modes

- **2 Players**: share one board, with or without a chess clock. Presets run from 1 + 0 bullet to 90 + 30 classical, as minutes plus seconds added per move.
- **VS AI**: play against a local decision model.
- **Practice**: place any pieces or paste a FEN, then solve the position. HINT shows what to play, EXPLAIN tells you why.

## AI models

The AI runs on your computer through [Ollama](https://ollama.com). Two-player games do not need it.

```sh
ollama pull tev1
ollama pull muse-glimmer
```

| Role | Works with | Used for |
| - | - | - |
| AI player and HINT | Decision models such as `tev1`, `d3`, `d1` | Rating candidate moves |
| Coach | Language models such as `muse-glimmer`, `qwen4` | Explaining the position in words |

The game lists every suitable model you have installed. Tap the model name in the menu to switch.

### How the AI picks a move

1. A small built-in search finds the eight most promising legal moves and works out hard facts for each, such as "wins 3 points" or "mate in 2".
2. The decision model rates each move from those facts.
3. The highest rated move is played.

The coach gets the same facts, because language models often invent chess moves when left on their own.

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

The code and artwork are under [AGPL-3.0](LICENSE). The fonts, Lilita One and Nunito, are under the SIL Open Font License in [assets](assets).
