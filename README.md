# Handoff Desk

Handoff Desk is a local macOS app that makes a Markdown handoff when it discovers a new program or plugin or detects changes in a watched project. It records changed paths, new Git commit subjects where available, and concrete handoff checks.

## Use the app

1. Open **Handoff Desk.app**. The first scan establishes a baseline for projects already on disk.
2. Open **Watched folders** to see the configured Codex and Claude workspaces. Select **Add folder** for a project elsewhere or a parent folder that should be checked for new projects.
3. After a change, allow about 30 seconds of quiet time plus the scan interval. **Scan now** records pending changes immediately. Open any brief to copy or export it as Markdown.
4. Enable **Open Handoff Desk at login** in **Watched folders** to start monitoring automatically after sign-in. Leave the app running to record changes as they happen.

Default discovery covers the standard local Codex workspace, Codex worktrees, and Claude scratch workspaces. Add any other project folders under **Watched folders**. File monitoring stays on your Mac and uses saved project files and Git metadata. For shared projects, add the local checkout and fetch or sync remote changes as usual.

The app scans every 10 seconds while running. It compares the latest state with the last stored baseline after a restart. Reverted intermediate edits between observations can be missed. A summary is derived from saved file changes and Git commit messages. Build and test results and author attribution require evidence from the project itself.

## Find a decision

Open **Decision Finder**, choose one watched Git project, and search by keywords or a GitHub pull request number such as `#123`. Results include matching local commit messages and merged pull requests from the GitHub origin. Select a result to see its source text and any rationale excerpts. Use **Load discussion** to retrieve pull request comments and reviews. GitHub links open the original evidence.

**Include GitHub** sends the selected repository and search keywords to GitHub. Turn it off to search just the local checkout. Public pull requests are searchable directly. Private pull requests need a signed-in GitHub CLI in a standard macOS package-manager location or at `~/.local/bin/gh`. Use **Open in GitHub** to repeat the search in your browser with your existing GitHub sign-in. Local Git search works offline. Search covers commit messages and pull request text and discussion.

## Build from source

On macOS 14 or later with Apple command-line tools, run `./build.sh` from this folder. Pass an output directory to override the default `build` folder. The packaged binary is for Apple silicon. Compiling on an Intel Mac produces an Intel binary.
