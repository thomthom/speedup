# SpeedUp

SpeedUp is a SketchUp extension that wraps the ruby-prof gem and Ruby's
`Benchmark`. ruby-prof is a C extension, and SketchUp can't compile gems, so
SpeedUp contains pre-built copies of it in `src/speedup/precompiled-gems`, one
for each Ruby version and platform. `SpeedUp > Setup` copies the one for the
running SketchUp into SketchUp's gems folder. `DevNotes.md` describes how a new
ruby-prof version is vendored.

## Vendored ruby-prof

`precompiled-gems` contains third-party code and binaries. Don't edit them by
hand. Update ruby-prof for a SketchUp version only where a newer version works
there, and leave the copies for older versions as they are. The `README.md`
compatibility table lists the vendored version for each SketchUp version.

| SketchUp    | Ruby | Ruby DLL (Windows)   |
| ----------- | ---- | -------------------- |
| 2027        | 3.4  | `x64-ucrt-ruby340`   |
| 2024–2026   | 3.2  | `x64-ucrt-ruby320`   |
| 2021.1–2023 | 2.7  | `x64-msvcrt-ruby270` |
| 2019–2020   | 2.5  | `x64-msvcrt-ruby250` |

ruby-prof 0.16 and 0.17 needed a patch to work in SketchUp 2017 and newer
(https://github.com/thomthom/ruby-prof). ruby-prof 1.4 and newer work unpatched.

## Checking a change in SketchUp

There are no tests. Check behaviour in a running SketchUp through the SketchUp
bridge. It is in `tools/sketchup-bridge` on the `dev/sketchup-bridge` branch of
https://github.com/thomthom/sketchup-extension-vscode-project, and its
`README.md` describes it.

`.mcp.json` expects that repository to be checked out next to this one. When it
is elsewhere, set `SKETCHUP_BRIDGE_DIR` to its `tools/sketchup-bridge` folder.
The MCP tools connect to the bridge on port 7203, or on the port in
`SKETCHUP_BRIDGE_PORT`. If the bridge isn't checked out, tell the user, and
don't clone it without asking.

- The bridge's default port, 7200, is the user's own SketchUp. Work in an
  instance of your own on the port the MCP tools use, and always pass `--port`
  to `client.rb`.
- Reuse a running instance, and leave it running when you are done, because
  every launch takes the keyboard focus from the user. Check first whether the
  port answers. Launch from the bridge repository with
  `ruby tools/debug-sketchup.rb <version> 7152 --bridge-port <port>`, where
  7152 is the debugger's port.
- A modal dialog blocks the bridge. `prompt_vendor_new_version` and
  `remove_installed_ruby_prof_from_sketchup` open message boxes, input boxes or
  folder pickers, so call the methods they wrap instead. `setup` only prints to
  the Ruby Console and can be called directly.
- SpeedUp isn't loaded at startup. Load it for the session with
  `$LOAD_PATH << '<repository>/src'; require 'speedup'`, using this
  repository's absolute path with forward slashes.
- A loaded ruby-prof binary stays loaded until SketchUp restarts.

To test Setup as a new user sees it, delete `ruby-prof-*` from the
`specifications`, `gems` and `extensions/*/*` folders under `Gem.dir` and under
`Gem.user_dir`, and restart SketchUp. SketchUp searches `Gem.user_dir`
(`%USERPROFILE%\.gem\ruby\<X.Y>.0`) too, so a ruby-prof installed there for a
standalone Ruby is loaded by SketchUp as well.

## RuboCop

Run `bundle exec rubocop` from PowerShell. The `Metrics/*` cops are advisory.
For any other offense in existing code, list the offenses with a proposed
handling before you fix or disable anything.

## Writing

Write comments, documentation and commit messages as complete, grammatical
English sentences, in the terms an experienced developer would use. Make text
shorter by leaving out what the reader doesn't need, never by dropping words
from sentences. Don't write a comment that restates what the code already says.
