# RayHub folder layout

- `loader.luau` is the shared entry point. It dispatches by `game.GameId` and fetches only the matching game loader.
- `ui_library.luau` is the reusable UI library source.
- `anime-dice/` contains the Anime Dice loader and tabs. It is currently unregistered.
- `steal-an-anime-pack/` contains the Shop, Miscellaneous and Settings tabs and game entry point registered for GameId `10701622575`.

To add a game, add a GameId-to-loader path to `loader.luau` and `test_loader.luau`, then add that game's loader and tabs under the repository root.
